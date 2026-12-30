import LapDuoCore
import SwiftUI
import UIKit

/// Visual style modes for the zero-resize Floating Mini Virtual Keyboard:
/// - `.spotlightBar`: Ultra-slim `44pt` single-line Chinese/Voice + quick keys bar (~94% desktop visible! Default!)
/// - `.compactFloating`: Option A — iPad-style `350pt` compact translucent floating card with free 2D drag anywhere on screen!
/// - `.fullWidthGlass`: Option B — 100% full-width ultra-thin `26%` ghost-glass keyboard for effortless two-thumb typing!
enum FloatingMiniKeyboardMode: Int, CaseIterable {
    case spotlightBar = 0
    case compactFloating = 1
    case fullWidthGlass = 2
}

enum FloatingKeyboardOpacityLevel: Int, CaseIterable {
    case balanced = 0   // 48% translucent frosted glass (Option A default)
    case ghost = 1      // 26% ultra-light ghost glass (Option B signature)
    case clear = 2      // 76% crisp high-contrast dark glass

    var next: FloatingKeyboardOpacityLevel {
        FloatingKeyboardOpacityLevel(rawValue: (rawValue + 1) % 3) ?? .balanced
    }

    var badgeText: String {
        switch self {
        case .balanced: return "半透"
        case .ghost: return "极透"
        case .clear: return "清晰"
        }
    }

    var backdropAlpha: Double {
        switch self {
        case .balanced: return 0.48
        case .ghost: return 0.24
        case .clear: return 0.78
        }
    }

    var materialAlpha: Double {
        switch self {
        case .balanced: return 0.45
        case .ghost: return 0.20
        case .clear: return 0.65
        }
    }

    var keyFillAlpha: Double {
        switch self {
        case .balanced: return 0.16
        case .ghost: return 0.24
        case .clear: return 0.14
        }
    }
}

/// Zero-Resize Floating Mini Virtual Keyboard Overlay (Option A Default + 1-Tap Option B Switch):
/// - Never shrinks or resizes the remote desktop behind it.
/// - Default opens as a `44pt` Spotlight single-line bar (`中文/语音直输 + 发送 + Esc + ⌫ + 展开键位`), keeping ~94% screen clear.
/// - Tapping `展开键位` smoothly opens Option A (`350pt` iPad-style compact card on wide screens, freely draggable anywhere via top grabber).
/// - 1-tap `全宽 / 窄卡` toggles seamlessly between Option A (compact draggable) and Option B (full-width ultra-thin ghost glass).
/// - 1-tap `透度` cycles `半透 (48%) -> 极透 (24%) -> 清晰 (78%)`.
struct FloatingMiniKeyboardOverlay: View {
    @ObservedObject var session: RemoteSessionClient
    @Binding var isPresented: Bool
    @Binding var autoFocusChinese: Bool
    let containerSize: CGSize
    let safeInsets: EdgeInsets
    let bottomClearance: CGFloat

    @State private var mode: FloatingMiniKeyboardMode = .spotlightBar
    @State private var opacityLevel: FloatingKeyboardOpacityLevel = .balanced
    @State private var activeModifiers: Set<RemoteKeyModifier> = []
    @State private var isSymbolPage: Bool = false
    @State private var showInlineChineseInExpanded: Bool = false
    @State private var chineseDraft: String = ""
    @FocusState private var isChineseFieldFocused: Bool

    // Free drag offset relative to default bottom-anchored position (persists while open; clamped inside screen!)
    @State private var settledOffset: CGSize = .zero
    @State private var liveDragDelta: CGSize = .zero
    // Tracks native iOS software keyboard height locally so ONLY the Spotlight bar lifts cleanly above it
    // without causing LapDuoRootView or the remote video stage to resize or flash black!
    @State private var systemKeyboardHeight: CGFloat = 0

    private let alphaRow1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private let alphaRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private let alphaRow3 = ["z", "x", "c", "v", "b", "n", "m"]

    private let symRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
    private let symRow2 = ["-", "/", ":", ";", "(", ")", "[", "]", "@", "\""]
    private let symRow3 = [".", ",", "?", "!", "'", "_", "\\", "=", "+"]

    private var isWideCanvas: Bool {
        containerSize.width >= 540
    }

    private var effectiveOpacityLevel: FloatingKeyboardOpacityLevel {
        // When user switches to Option B full-width and hasn't forced clear, lean toward ghost transparency
        opacityLevel
    }

    var body: some View {
        let cardWidth = computeCardWidth()
        let estHeight = estimatedCardHeight()
        let effectiveBottomClearance = max(bottomClearance, systemKeyboardHeight + 10)
        let clampedOffset = clampOffset(
            CGSize(width: settledOffset.width + liveDragDelta.width, height: settledOffset.height + liveDragDelta.height),
            cardWidth: cardWidth,
            cardHeight: estHeight,
            activeBottomClearance: effectiveBottomClearance
        )

        VStack {
            Spacer(minLength: 0)

            Group {
                switch mode {
                case .spotlightBar:
                    spotlightSingleLineBar
                case .compactFloating, .fullWidthGlass:
                    expandedFloatingKeyboard
                }
            }
            .frame(width: cardWidth)
            .offset(x: clampedOffset.width, y: clampedOffset.height)
            .padding(.bottom, effectiveBottomClearance)
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .onChange(of: containerSize) { _, _ in
            let bc = max(bottomClearance, systemKeyboardHeight + 10)
            settledOffset = clampOffset(settledOffset, cardWidth: computeCardWidth(), cardHeight: estimatedCardHeight(), activeBottomClearance: bc)
        }
        .onAppear {
            if autoFocusChinese {
                mode = .spotlightBar
                autoFocusChinese = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    isChineseFieldFocused = true
                }
            }
        }
        .onChange(of: autoFocusChinese) { _, shouldFocus in
            if shouldFocus {
                mode = .spotlightBar
                autoFocusChinese = false
                isChineseFieldFocused = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            if let rect = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                let overlap = max(0, containerSize.height - rect.minY)
                let resolved = overlap > 40 ? min(rect.height, overlap) : 0
                withAnimation(.easeOut(duration: 0.22)) {
                    systemKeyboardHeight = resolved
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.20)) {
                systemKeyboardHeight = 0
            }
        }
    }

    // MARK: - Mode 1: Ultra-Slim 44pt Spotlight Single-Line Input Bar (Default — ~94% Screen Unobstructed!)

    private var spotlightSingleLineBar: some View {
        HStack(spacing: 6) {
            // Drag handle (vertical & horizontal free drag!)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.42))
                .frame(width: 18, height: 32)
                .contentShape(Rectangle())
                .gesture(freeDragGesture())

            // Direct Chinese / Voice input field
            HStack(spacing: 5) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.cyan)

                TextField("中文 / 语音直发电脑...", text: $chineseDraft)
                    .focused($isChineseFieldFocused)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white)
                    .submitLabel(.send)
                    .onSubmit {
                        sendChineseText(withEnter: true)
                    }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.36))
                    .overlay(Capsule().strokeBorder(LapDuoTheme.cyan.opacity(0.42), lineWidth: 0.7))
            )

            Button {
                if !chineseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sendChineseText(withEnter: true)
                } else {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    session.sendKey(key: "enter", modifiers: [])
                }
            } label: {
                Text(chineseDraft.isEmpty ? "⏎" : "发送⏎")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Capsule().fill(LapDuoTheme.emerald))
            }
            .buttonStyle(.plain)

            if isWideCanvas {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    session.sendKey(key: "esc", modifiers: [])
                } label: {
                    Text("Esc")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }

            Button {
                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                session.sendKey(key: "backspace", modifiers: [])
            } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)

            // Expand into Option A compact floating keyboard!
            Button {
                TapticEngineManager.shared.mechKeyPress(isModifier: true)
                isChineseFieldFocused = false
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    mode = .compactFloating
                    showInlineChineseInExpanded = false
                    // On wide screen, gracefully nudge compact card to bottom-left so right-side chat box is 100% open!
                    if isWideCanvas && abs(settledOffset.width) < 10 {
                        settledOffset.width = -max(0, (containerSize.width - 360) * 0.5 - 18)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("键位")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(LapDuoTheme.emerald)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(
                    Capsule()
                        .fill(LapDuoTheme.emerald.opacity(0.20))
                        .overlay(Capsule().strokeBorder(LapDuoTheme.emerald.opacity(0.45), lineWidth: 0.7))
                )
            }
            .buttonStyle(.plain)

            Button {
                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                isChineseFieldFocused = false
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isPresented = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.86))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(
            Capsule()
                .fill(Color(red: 0.08, green: 0.085, blue: 0.098).opacity(0.56))
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .opacity(0.52)
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                .shadow(color: Color.black.opacity(0.38), radius: 14, x: 0, y: 6)
        )
    }

    // MARK: - Mode 2 & 3: Option A (`350pt` Draggable Compact) & Option B (Full-Width Ultra-Thin Ghost)

    private var expandedFloatingKeyboard: some View {
        let isOptionB = (mode == .fullWidthGlass)
        let keyH: CGFloat = isOptionB ? 29 : 31
        let shifted = activeModifiers.contains(.shift)

        return VStack(spacing: 4) {
            // Single merged ultra-compact grabber + function + utility bar (saves 30pt of height!)
            HStack(spacing: 4) {
                // Free-drag grabber pill (drag anywhere on screen!)
                HStack(spacing: 3) {
                    Capsule()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 20, height: 3)
                }
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
                .gesture(freeDragGesture())

                // Scrollable compact modifiers + arrows + Chinese trigger
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3.5) {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                showInlineChineseInExpanded.toggle()
                                isChineseFieldFocused = showInlineChineseInExpanded
                            }
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("中文")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(showInlineChineseInExpanded ? Color.black : LapDuoTheme.cyan)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(showInlineChineseInExpanded ? LapDuoTheme.cyan : LapDuoTheme.cyan.opacity(0.22))
                            )
                        }
                        .buttonStyle(.plain)

                        miniActionChip("Esc", key: "esc")
                        miniModChip("Ctrl", mod: .ctrl)
                        miniModChip("Alt", mod: .alt)
                        miniModChip("Win", mod: .win)
                        miniActionChip("Tab", key: "tab")
                        miniActionChip("←", key: "left")
                        miniActionChip("↑", key: "up")
                        miniActionChip("↓", key: "down")
                        miniActionChip("→", key: "right")
                        miniActionChip("Del", key: "delete")
                    }
                }
                .frame(height: 24)

                // Right compact controls: Opacity + Wide/Narrow (A <-> B) + Collapse to 44pt Bar + Close
                HStack(spacing: 3.5) {
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                        withAnimation(.easeInOut(duration: 0.18)) {
                            opacityLevel = opacityLevel.next
                        }
                    } label: {
                        Text(opacityLevel.badgeText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(LapDuoTheme.emerald)
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(LapDuoTheme.emerald.opacity(0.20))
                            )
                    }
                    .buttonStyle(.plain)

                    // 1-tap Option A <-> Option B toggle (visible whenever screen is wide enough to distinguish)
                    if isWideCanvas {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                if mode == .compactFloating {
                                    mode = .fullWidthGlass
                                    opacityLevel = .ghost
                                    settledOffset.width = 0
                                } else {
                                    mode = .compactFloating
                                    opacityLevel = .balanced
                                    settledOffset.width = -max(0, (containerSize.width - 360) * 0.5 - 18)
                                }
                            }
                        } label: {
                            Text(isOptionB ? "窄卡" : "全宽")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .padding(.horizontal, 6)
                                .frame(height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.white.opacity(0.15))
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    // Collapse to 44pt single-line Spotlight bar
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                        isChineseFieldFocused = false
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            mode = .spotlightBar
                            settledOffset.width = 0
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.13)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                        isChineseFieldFocused = false
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            isPresented = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .contentShape(Rectangle())
            .gesture(freeDragGesture())

            if showInlineChineseInExpanded {
                HStack(spacing: 5) {
                    TextField("输入中文或语音听写，直发电脑...", text: $chineseDraft)
                        .focused($isChineseFieldFocused)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white)
                        .submitLabel(.send)
                        .onSubmit {
                            sendChineseText(withEnter: true)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LapDuoTheme.cyan.opacity(0.45), lineWidth: 0.7))
                        )

                    Button {
                        sendChineseText(withEnter: true)
                    } label: {
                        Text("发送⏎")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 8).fill(LapDuoTheme.emerald))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Row 1
            HStack(spacing: 3) {
                ForEach(isSymbolPage ? symRow1 : alphaRow1, id: \.self) { ch in
                    miniCharKey(ch, shifted: shifted, height: keyH)
                }
            }

            // Row 2
            HStack(spacing: 3) {
                if !isSymbolPage {
                    Spacer(minLength: isOptionB ? 16 : 6)
                }
                ForEach(isSymbolPage ? symRow2 : alphaRow2, id: \.self) { ch in
                    miniCharKey(ch, shifted: shifted, height: keyH)
                }
                if !isSymbolPage {
                    Spacer(minLength: isOptionB ? 16 : 6)
                }
            }

            // Row 3: Shift + Z..M + Backspace
            HStack(spacing: 3) {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    if activeModifiers.contains(.shift) {
                        activeModifiers.remove(.shift)
                    } else {
                        activeModifiers.insert(.shift)
                    }
                } label: {
                    Image(systemName: shifted ? "shift.fill" : "shift")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(shifted ? Color.black : Color.white)
                        .frame(width: isOptionB ? 48 : 34, height: keyH)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(shifted ? LapDuoTheme.emerald : Color.white.opacity(effectiveOpacityLevel.keyFillAlpha + 0.04))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)

                ForEach(isSymbolPage ? symRow3 : alphaRow3, id: \.self) { ch in
                    miniCharKey(ch, shifted: shifted, height: keyH)
                }

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    session.sendKey(key: "backspace", modifiers: Array(activeModifiers))
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white)
                        .frame(width: isOptionB ? 48 : 34, height: keyH)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(effectiveOpacityLevel.keyFillAlpha + 0.04))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)
            }

            // Row 4: 123/ABC + Space + Enter
            HStack(spacing: 4) {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    isSymbolPage.toggle()
                } label: {
                    Text(isSymbolPage ? "ABC" : "123")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                        .frame(width: isOptionB ? 60 : 46, height: keyH)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(effectiveOpacityLevel.keyFillAlpha + 0.04))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    session.sendKey(key: "space", modifiers: Array(activeModifiers))
                    activeModifiers.removeAll()
                } label: {
                    Text("空格")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .frame(maxWidth: .infinity, minHeight: keyH, maxHeight: keyH)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(effectiveOpacityLevel.keyFillAlpha))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    session.sendKey(key: "enter", modifiers: Array(activeModifiers))
                    activeModifiers.removeAll()
                } label: {
                    Text("回车 ⏎")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.black)
                        .frame(width: isOptionB ? 76 : 58, height: keyH)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(LapDuoTheme.emerald.opacity(effectiveOpacityLevel == .ghost ? 0.80 : 0.92))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.075, green: 0.080, blue: 0.095).opacity(effectiveOpacityLevel.backdropAlpha))
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .opacity(effectiveOpacityLevel.materialAlpha)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(effectiveOpacityLevel == .ghost ? 0.24 : 0.42), radius: 16, x: 0, y: 6)
        )
    }

    // MARK: - Keycap & Drag Geometry Helpers

    private func miniCharKey(_ ch: String, shifted: Bool, height: CGFloat) -> some View {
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
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)
                .shadow(color: Color.black.opacity(0.72), radius: 1.5, x: 0, y: 1)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(effectiveOpacityLevel == .ghost ? 0.44 : 0.36))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.55)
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
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.9))
                .padding(.horizontal, 6.5)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? LapDuoTheme.emerald : Color.white.opacity(0.14))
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
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(.horizontal, 6.5)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
    }

    private func freeDragGesture() -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { val in
                liveDragDelta = val.translation
            }
            .onEnded { val in
                let next = CGSize(
                    width: settledOffset.width + val.translation.width,
                    height: settledOffset.height + val.translation.height
                )
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    let bc = max(bottomClearance, systemKeyboardHeight + 10)
                    settledOffset = clampOffset(next, cardWidth: computeCardWidth(), cardHeight: estimatedCardHeight(), activeBottomClearance: bc)
                    liveDragDelta = .zero
                }
            }
    }

    private func computeCardWidth() -> CGFloat {
        let maxAvail = max(240, containerSize.width - 16)
        switch mode {
        case .spotlightBar:
            return isWideCanvas ? min(520, maxAvail * 0.72) : maxAvail
        case .compactFloating:
            return isWideCanvas ? min(360, max(320, containerSize.width * 0.44)) : maxAvail
        case .fullWidthGlass:
            return maxAvail
        }
    }

    private func estimatedCardHeight() -> CGFloat {
        switch mode {
        case .spotlightBar:
            return 44
        case .compactFloating:
            return showInlineChineseInExpanded ? 204 : 170
        case .fullWidthGlass:
            return showInlineChineseInExpanded ? 196 : 162
        }
    }

    private func clampOffset(_ raw: CGSize, cardWidth: CGFloat, cardHeight: CGFloat, activeBottomClearance: CGFloat) -> CGSize {
        let maxX = max(0, (containerSize.width - cardWidth) * 0.5 - 8)
        let minY = -(max(0, containerSize.height - activeBottomClearance - cardHeight - max(16, safeInsets.top + 8)))
        let maxY: CGFloat = max(0, activeBottomClearance - max(10, safeInsets.bottom + 4))
        return CGSize(
            width: min(maxX, max(-maxX, raw.width)),
            height: min(maxY, max(minY, raw.height))
        )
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
