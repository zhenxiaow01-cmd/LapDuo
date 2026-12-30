import LapDuoCore
import SwiftUI

/// Single-row `28pt` MacBook-style OLED AI TouchBar hugging the hinge crease:
/// Replaces the old 2-row bloated header stack while keeping 100% of controls off the upper display.
struct AIMacroStripView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?

    @Binding var coverDeckMode: CoverCompactDeckMode
    @Binding var isFullScreenDesktop: Bool
    @Binding var showFloatingMiniKeyboard: Bool
    @Binding var showDictationOverlay: Bool
    var onOpenWindowSwitcher: () -> Void
    var onOpenMacroEditor: () -> Void

    @State private var firedMacroId: String?
    @State private var promptDraft = ""
    @FocusState private var isPromptFieldFocused: Bool

    var body: some View {
        ZStack {
            if showDictationOverlay {
                inlineDictationBar
            } else {
                touchBarMainRow
            }
        }
        .frame(height: 30)
        .onChange(of: showDictationOverlay) { _, active in
            if active {
                isPromptFieldFocused = true
            }
        }
    }

    // MARK: - Sleek Single-Row `30pt` OLED TouchBar

    private var touchBarMainRow: some View {
        HStack(spacing: 6) {
            // 1. Minimal live telemetry pill (emerald P2P/HEVC live beacon; fixedSize prevents squashing!)
            HStack(spacing: 4) {
                Circle()
                    .fill(LapDuoTheme.emerald)
                    .frame(width: 5.5, height: 5.5)
                Text("\(session.routeBadge) \(max(1, session.measuredFPS))f")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(LapDuoTheme.emerald.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LapDuoTheme.emerald.opacity(0.32), lineWidth: 0.6)
                    )
            )

            // 2. Scrollable Flat OLED AI Macro Keycaps
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    if session.deckLayout == .trackpadOnly || (posture == .coverCompact && coverDeckMode != .fullKeyboard) {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            showDictationOverlay = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.cyan)
                                Text("中文")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(LapDuoTheme.textPrimary)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(LapDuoTheme.keycap)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(settings.aiMacros) { macro in
                        touchBarMacroPill(macro)
                    }
                }
            }

            // 3. Right Compact Utility Icons (`⤢` Full-Screen Hide Keyboard + `⌨️` Layout + `⏻ 休眠` + `⋯` Menu)
            HStack(spacing: 4) {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        isFullScreenDesktop = true
                    }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.emerald)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(LapDuoTheme.keycap)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("隐藏键盘全屏显示桌面")

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                        if posture == .coverCompact {
                            // On Outer Cover Display: pop up translucent Floating Mini Keyboard OVER screen (ZERO screen shrinking!)
                            showFloatingMiniKeyboard.toggle()
                        } else {
                            session.deckLayout = (session.deckLayout == .laptopCDeck) ? .trackpadOnly : .laptopCDeck
                        }
                    }
                } label: {
                    let icon = (posture == .coverCompact)
                        ? (showFloatingMiniKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                        : (session.deckLayout == .laptopCDeck ? "keyboard.chevron.compact.down" : "keyboard")
                    let tint = (posture == .coverCompact && showFloatingMiniKeyboard) || (posture != .coverCompact && session.deckLayout == .trackpadOnly)
                        ? LapDuoTheme.emerald
                        : LapDuoTheme.textPrimary
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(LapDuoTheme.keycap)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    TapticEngineManager.shared.trackpadPressDown()
                    session.disconnect()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "power")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("休眠")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(LapDuoTheme.textPrimary)
                    .padding(.horizontal, 7)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
                            )
                    )
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            isFullScreenDesktop = true
                        }
                    } label: {
                        Label("隐藏键盘 · 全屏显示桌面", systemImage: "arrow.up.left.and.arrow.down.right")
                    }

                    if posture == .coverCompact {
                        Button {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                showFloatingMiniKeyboard = false
                                coverDeckMode = coverDeckMode.next
                            }
                        } label: {
                            Label(
                                coverDeckMode == .compactTrackpad ? "外屏切换内嵌 5 行大键盘" : "外屏切回大屏紧凑触控板",
                                systemImage: "rectangle.split.1x2"
                            )
                        }
                    }

                    Menu {
                        ForEach(StreamQualityPreset.allCases, id: \.self) { preset in
                            Button {
                                settings.qualityPreset = preset
                                session.setQualityPreset(preset, fps: settings.streamFPS, quality: settings.streamQuality)
                            } label: {
                                if settings.qualityPreset == preset {
                                    Label("\(preset.title)（当前）", systemImage: "checkmark")
                                } else {
                                    Text(preset.title)
                                }
                            }
                        }
                    } label: {
                        Label("画质模式：\(settings.qualityPreset.title)", systemImage: "sparkles.tv")
                    }

                    Button {
                        let next: UpperStageMode = (session.upperMode == .desktop) ? .terminal : .desktop
                        session.setUpperMode(next, fps: settings.streamFPS, quality: settings.streamQuality)
                    } label: {
                        Label(
                            session.upperMode == .desktop ? "切换到远程终端 (PowerShell)" : "切回远程桌面画面",
                            systemImage: session.upperMode == .desktop ? "terminal" : "display"
                        )
                    }

                    Button {
                        session.refreshWindows()
                        onOpenWindowSwitcher()
                    } label: {
                        Label("切换电脑活跃窗口...", systemImage: "macwindow.on.rectangle")
                    }

                    Button {
                        session.pointerMode = (session.pointerMode == .directTouch) ? .virtualPointer : .directTouch
                    } label: {
                        Label(
                            session.pointerMode == .directTouch ? "屏幕触摸：已开启（点此关闭）" : "屏幕触摸：已关闭（点此开启）",
                            systemImage: session.pointerMode == .directTouch ? "hand.tap.fill" : "hand.tap"
                        )
                    }

                    if session.zoomScale > 1.02 {
                        Button {
                            session.zoomScale = 1.0
                        } label: {
                            Label("复位画面缩放 (1.0x)", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                    }

                    Button {
                        session.pushLocalClipboardToHost()
                    } label: {
                        Label("推送手机剪贴板到电脑", systemImage: "doc.on.clipboard")
                    }

                    Button {
                        session.sendRemoteLockScreen()
                    } label: {
                        Label("锁定远程电脑屏幕 (Win+L)", systemImage: "lock")
                    }

                    Button {
                        onOpenMacroEditor()
                    } label: {
                        Label("自定义 AI 快捷宏按键...", systemImage: "slider.horizontal.3")
                    }

                    Divider()

                    Button(role: .destructive) {
                        session.disconnect()
                    } label: {
                        Label("断开远程连接", systemImage: "power")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .frame(width: 28, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(LapDuoTheme.keycap)
                        )
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func touchBarMacroPill(_ macro: AIMacroButton) -> some View {
        let accent = LapDuoTheme.color(fromHex: macro.accentHex)
        let isFiring = firedMacroId == macro.id
        return Button {
            firedMacroId = macro.id
            session.triggerMacro(macro)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                if firedMacroId == macro.id {
                    firedMacroId = nil
                }
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(isFiring ? Color.black : accent)
                    .frame(width: 4.5, height: 4.5)
                Text(macro.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isFiring ? Color.black : LapDuoTheme.textPrimary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isFiring ? accent : LapDuoTheme.keycap)
            )
            .scaleEffect(isFiring ? 0.96 : 1.0)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Temporary Single-Row Chinese / Voice Direct-Inject Overlay (Auto-Closes After Send)

    private var inlineDictationBar: some View {
        HStack(spacing: 5) {
            Button {
                isPromptFieldFocused = false
                showDictationOverlay = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(LapDuoTheme.textSecondary)
                    .frame(width: 26, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LapDuoTheme.keycap))
            }
            .buttonStyle(.plain)

            TextField("输入或语音说出中文，直发电脑输入框...", text: $promptDraft)
                .focused($isPromptFieldFocused)
                .font(.system(size: 12.5))
                .foregroundStyle(LapDuoTheme.textPrimary)
                .submitLabel(.send)
                .onSubmit {
                    submitPrompt(withEnter: true)
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LapDuoTheme.cyan.opacity(0.45), lineWidth: 0.8)
                        )
                )

            Button {
                submitPrompt(withEnter: false)
            } label: {
                Text("填入")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LapDuoTheme.keycap))
            }
            .buttonStyle(.plain)

            Button {
                submitPrompt(withEnter: true)
            } label: {
                Text("发送⏎")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LapDuoTheme.amber))
            }
            .buttonStyle(.plain)
        }
    }

    private func submitPrompt(withEnter: Bool) {
        let trimmed = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            TapticEngineManager.shared.aiMacroFire()
            session.injectPromptText(trimmed, submitEnter: withEnter)
            promptDraft = ""
        }
        isPromptFieldFocused = false
        showDictationOverlay = false
    }
}
