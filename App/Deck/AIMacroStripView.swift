import LapDuoCore
import SwiftUI

/// Top row of the Lower Display (immediately below the physical fold crease):
/// 1. Compact Hardware Status & Mode Switch Rail (keeps Upper Display 100% free of floating UI!)
/// 2. Sculpted Mechanical AI Shortcut Macro Strip (`继续 ⏎`, `确认执行`, `切反重力`, `粘贴 ^V`, `+ 自定义`)
/// 3. Expandable Native Chinese / Voice Direct-Inject Bar (`整句中文/语音直输电脑`)
struct AIMacroStripView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?

    var onOpenWindowSwitcher: () -> Void
    var onOpenMacroEditor: () -> Void

    @State private var firedMacroId: String?
    @State private var showQuickPromptBar = false
    @State private var promptDraft = ""
    @FocusState private var isPromptFieldFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            // 1. Ultra-compact hardware console rail (lives on lower deck so upper screen is 100% pure!)
            consoleModeRail

            // 2. Signature AI Macro Keycap Strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    // Quick Chinese / Voice dictation toggle keycap
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        withAnimation(.easeOut(duration: 0.16)) {
                            showQuickPromptBar.toggle()
                        }
                        if showQuickPromptBar {
                            isPromptFieldFocused = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.and.signal.meter.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(showQuickPromptBar ? Color.black : LapDuoTheme.cyan)
                            Text("中文/语音直输")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(showQuickPromptBar ? Color.black : LapDuoTheme.textPrimary)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(showQuickPromptBar ? LapDuoTheme.cyan : LapDuoTheme.surfaceElevated)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(LapDuoTheme.cyan.opacity(0.45), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)

                    // User's AI Macro Keycaps
                    ForEach(settings.aiMacros) { macro in
                        macroKeycap(macro)
                    }

                    // Edit / Add Custom AI Macro Keycap
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        onOpenMacroEditor()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11, weight: .semibold))
                            Text("编组")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(LapDuoTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(LapDuoTheme.surface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 1)
            }

            // 3. Optional Native Chinese / iOS Voice Dictation Direct-Inject Input Bar
            if showQuickPromptBar {
                HStack(spacing: 6) {
                    TextField("输入或语音说出整句中文，直发电脑当前输入框...", text: $promptDraft)
                        .focused($isPromptFieldFocused)
                        .font(.system(size: 13))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .submitLabel(.send)
                        .onSubmit {
                            submitPrompt(withEnter: true)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(LapDuoTheme.canvasBg)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(LapDuoTheme.cyan.opacity(0.45), lineWidth: 1)
                                )
                        )

                    Button {
                        submitPrompt(withEnter: false)
                    } label: {
                        Text("仅输入")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(LapDuoTheme.textPrimary)
                            .padding(.horizontal, 9)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(LapDuoTheme.surfaceElevated)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        submitPrompt(withEnter: true)
                    } label: {
                        Text("发送 ⏎")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(LapDuoTheme.amber)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var consoleModeRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                // Live telemetry LED badge
                HStack(spacing: 5) {
                    Circle()
                        .fill(LapDuoTheme.emerald)
                        .frame(width: 6, height: 6)
                    Text(telemetryBadgeText)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    Capsule()
                        .fill(LapDuoTheme.canvasBg)
                        .overlay(Capsule().strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1))
                )

                // Upper Stage Mode: Remote Desktop <-> Remote Terminal
                ForEach(UpperStageMode.allCases, id: \.self) { mode in
                    let active = session.upperMode == mode
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        session.setUpperMode(mode, fps: settings.streamFPS, quality: settings.streamQuality)
                    } label: {
                        Text(mode.title)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(active ? Color.black : LapDuoTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(
                                Capsule().fill(active ? LapDuoTheme.amber : LapDuoTheme.surface)
                            )
                    }
                    .buttonStyle(.plain)
                }

                // Lower Deck Layout: Trackpad / Split / Keyboard
                ForEach(LowerDeckLayout.allCases, id: \.self) { layout in
                    let active = session.deckLayout == layout
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        session.deckLayout = layout
                    } label: {
                        Text(layout.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(active ? LapDuoTheme.amber : LapDuoTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(
                                Capsule()
                                    .fill(LapDuoTheme.surface)
                                    .overlay(
                                        Capsule().strokeBorder(active ? LapDuoTheme.amber.opacity(0.75) : LapDuoTheme.borderSubtle, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }

                // Pointer vs Direct-Touch Switch
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    session.pointerMode = (session.pointerMode == .virtualPointer) ? .directTouch : .virtualPointer
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: session.pointerMode == .virtualPointer ? "cursorarrow" : "hand.tap")
                            .font(.system(size: 10, weight: .semibold))
                        Text(session.pointerMode.title)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(session.pointerMode == .directTouch ? LapDuoTheme.cyan : LapDuoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(Capsule().fill(LapDuoTheme.surface))
                }
                .buttonStyle(.plain)

                // Remote Window Switcher
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    session.refreshWindows()
                    onOpenWindowSwitcher()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 10, weight: .semibold))
                        Text("切窗口")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(LapDuoTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(Capsule().fill(LapDuoTheme.surface))
                }
                .buttonStyle(.plain)

                // Reset Zoom (if zoomed in)
                if session.zoomScale > 1.02 {
                    Button {
                        TapticEngineManager.shared.mechKeyPress()
                        withAnimation(.easeOut(duration: 0.18)) {
                            session.zoomScale = 1.0
                        }
                    } label: {
                        Text(String(format: "%.1fx 复位", session.zoomScale))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(LapDuoTheme.cyan)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Capsule().fill(LapDuoTheme.surface))
                    }
                    .buttonStyle(.plain)
                }

                // Sync Phone Clipboard -> PC
                Button {
                    TapticEngineManager.shared.mechKeyPress()
                    session.pushLocalClipboardToHost()
                } label: {
                    Text("推剪贴板")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Capsule().fill(LapDuoTheme.surface))
                }
                .buttonStyle(.plain)

                // Disconnect
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    session.disconnect()
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(LapDuoTheme.crimson)
                        .frame(width: 28, height: 26)
                        .background(Capsule().fill(LapDuoTheme.surface))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func macroKeycap(_ macro: AIMacroButton) -> some View {
        let accent = LapDuoTheme.color(fromHex: macro.accentHex)
        let isFiring = firedMacroId == macro.id
        return Button {
            firedMacroId = macro.id
            session.triggerMacro(macro)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 220_000_000)
                if firedMacroId == macro.id {
                    firedMacroId = nil
                }
            }
        } label: {
            VStack(spacing: 0) {
                // Illuminated top mechanical switch LED bar
                Capsule()
                    .fill(accent)
                    .frame(height: 2.5)
                    .padding(.horizontal, 8)
                    .padding(.top, 3)

                HStack(spacing: 5) {
                    Image(systemName: macro.sfSymbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isFiring ? Color.black : accent)
                    Text(macro.title)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(isFiring ? Color.black : LapDuoTheme.textPrimary)
                }
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isFiring ? accent : LapDuoTheme.keycap)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(accent.opacity(0.35), lineWidth: 1)
                    )
            )
            .scaleEffect(isFiring ? 0.96 : 1.0)
        }
        .buttonStyle(.plain)
    }

    private var telemetryBadgeText: String {
        let anglePart: String
        if let deg = hingeDegrees {
            anglePart = "\(Int(deg.rounded()))°"
        } else {
            anglePart = posture == .laptopHalfFold ? "折本" : "双屏"
        }
        return "\(session.routeBadge) · \(anglePart) · \(session.latencyMs)ms · \(max(1, session.measuredFPS))fps"
    }

    private func submitPrompt(withEnter: Bool) {
        let trimmed = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        TapticEngineManager.shared.aiMacroFire()
        session.injectPromptText(trimmed, submitEnter: withEnter)
        promptDraft = ""
    }
}
