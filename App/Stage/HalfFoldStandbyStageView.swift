import LapDuoCore
import SwiftUI

/// Half-Fold Hardware-Native Standby Laptop Stage (for iPhone Duo bent ~90°-135°):
/// - Upper screen is ALREADY the sleeping computer display (cached blurred desktop + lock clock + P2P badge).
/// - Lower screen is ALREADY the sleeping recessed anodized keyboard (only top-right circular Power/Touch ID glows emerald)
///   + Force-Touch trackpad (`轻触触控板唤醒桌面`).
/// - Tapping the upper lock screen, glowing Power key, or trackpad wakes IN PLACE with ZERO page switch!
struct HalfFoldStandbyStageView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let layout: DuoLaptopGeometry
    let hingeDegrees: Double?

    @Binding var selectedHostIndex: Int
    var onOpenHalfSheet: () -> Void
    var onWakeHost: (HostPairingPayload, UpperStageMode) -> Void

    @State private var pulsePower = false

    private var activeHost: HostPairingPayload? {
        guard !settings.savedHosts.isEmpty else { return nil }
        let idx = min(max(0, selectedHostIndex), settings.savedHosts.count - 1)
        return settings.savedHosts[idx]
    }

    private var isConnecting: Bool {
        if case .connecting = session.state { return true }
        return false
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LapDuoTheme.canvasBg.ignoresSafeArea()

            // 1. Upper Screen: In-Place Sleeping Computer Monitor (no page switch on wake!)
            upperSleepingMonitor
                .frame(width: layout.upperStageRect.width, height: layout.upperStageRect.height)
                .offset(x: layout.upperStageRect.minX, y: layout.upperStageRect.minY)

            // 2. Physical Crease Divider (glows emerald when waking)
            if let seam = layout.hingeCreaseRect, seam.width > 0, seam.height > 0 {
                ZStack {
                    Color(red: 0.048, green: 0.050, blue: 0.055)
                    Capsule()
                        .fill(isConnecting ? LapDuoTheme.emerald : Color.white.opacity(0.24))
                        .frame(
                            width: seam.width >= seam.height ? (isConnecting ? min(180, seam.width * 0.6) : 52) : 2,
                            height: seam.width >= seam.height ? 2 : 44
                        )
                        .shadow(color: isConnecting ? LapDuoTheme.emerald.opacity(0.85) : Color.clear, radius: 8)
                }
                .frame(width: seam.width, height: seam.height)
                .offset(x: seam.minX, y: seam.minY)
                .animation(.easeInOut(duration: 0.35), value: isConnecting)
            }

            // 3. Lower Screen: Sleeping Dimmed C-Deck Keyboard + Glowing Power Key + Trackpad
            if let lowerRect = layout.lowerDeckRect {
                lowerSleepingDeck
                    .frame(width: lowerRect.width, height: lowerRect.height)
                    .offset(x: lowerRect.minX, y: lowerRect.minY)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                pulsePower = true
            }
        }
    }

    // MARK: - Upper Sleeping Monitor

    private var upperSleepingMonitor: some View {
        ZStack {
            if let host = activeHost, let snap = session.lastSnapshot(for: host) {
                Image(uiImage: snap)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: isConnecting ? 1.5 : 8.0)
                    .scaleEffect(isConnecting ? 1.0 : 1.05)
                    .animation(.easeOut(duration: 0.5), value: isConnecting)
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.065, green: 0.075, blue: 0.098),
                        Color(red: 0.082, green: 0.086, blue: 0.102)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            LinearGradient(
                colors: [Color.black.opacity(0.28), Color.black.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 10) {
                Spacer()

                if isConnecting {
                    // Transparent WorkBuddy linear step bar right inside the sharpening monitor
                    wakeLinearStepPill
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                } else if let host = activeHost {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        Text(Self.clockString(for: ctx.date))
                            .font(.system(size: 56, weight: .light, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                    }

                    Text("\(host.hostName) · 上次桌面快照已缓存")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))

                    HStack(spacing: 7) {
                        Circle()
                            .fill(LapDuoTheme.emerald)
                            .frame(width: 7, height: 7)
                        Text("\(host.formattedDeviceCode) · UDP P2P 免密就绪")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.95))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.52))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8))
                    )
                    .padding(.top, 4)

                    if case .failed(let err) = session.state {
                        Text(err)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LapDuoTheme.crimson)
                            .padding(.top, 4)
                    }
                } else {
                    Text("你好 · 折本")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Color.white)
                    Text("点击下方「设备与配对」输入 9 位识别码或扫码绑定")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.72))
                }

                Spacer()

                if !isConnecting && activeHost != nil {
                    Text("[ 按右上角发光电源键或轻触触控板立即解锁进入桌面 ]")
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .padding(.bottom, 14)
                }
            }
            .padding(.horizontal, 20)
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isConnecting else { return }
            if let host = activeHost {
                TapticEngineManager.shared.trackpadPressDown()
                onWakeHost(host, .desktop)
            } else {
                onOpenHalfSheet()
            }
        }
    }

    // MARK: - Lower Sleeping Dimmed C-Deck Keyboard + Glowing Power Key

    private var lowerSleepingDeck: some View {
        ZStack {
            LapDuoTheme.deckBg

            VStack(spacing: 7) {
                // Slim top status & menu strip
                HStack(spacing: 8) {
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: true)
                        onOpenHalfSheet()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11, weight: .semibold))
                            Text(activeHost == nil ? "绑定电脑" : "设备与设置")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(LapDuoTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(
                            Capsule()
                                .fill(LapDuoTheme.surfaceElevated)
                                .overlay(Capsule().strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 0.8))
                        )
                    }
                    .buttonStyle(.plain)

                    if settings.savedHosts.count > 1 {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: false)
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                selectedHostIndex = (selectedHostIndex + 1) % settings.savedHosts.count
                            }
                        } label: {
                            Text("切主机 ⇄")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(LapDuoTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(Capsule().fill(Color.white.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    let degText = hingeDegrees.map { "FOLD \(Int($0.rounded()))° · SLEEP" } ?? "LAPTOP · SLEEP"
                    Text(degText)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.textMuted)
                }

                GeometryReader { geo in
                    let spacing: CGFloat = 7
                    let kbH = floor((geo.size.height - spacing) * 0.55)
                    let padH = max(64, geo.size.height - spacing - kbH)

                    VStack(spacing: spacing) {
                        sleepingKeyboardWell
                            .frame(width: geo.size.width, height: kbH)

                        // Force-Touch Trackpad Wake Surface
                        Button {
                            guard !isConnecting else { return }
                            if let host = activeHost {
                                TapticEngineManager.shared.trackpadPressDown()
                                onWakeHost(host, .desktop)
                            } else {
                                onOpenHalfSheet()
                            }
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(LapDuoTheme.trackpadSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.8)
                                    )

                                Text(isConnecting ? "正在同步远程桌面..." : "轻触触控板唤醒桌面")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.textMuted)
                            }
                            .frame(width: floor(geo.size.width * 0.76), height: padH)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.top, 7)
            .padding(.horizontal, 9)
            .padding(.bottom, 8)
        }
    }

    private var sleepingKeyboardWell: some View {
        let rows: [[String]] = [
            ["esc", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "PWR"],
            ["tab", "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"],
            ["caps", "A", "S", "D", "F", "G", "H", "J", "K", "L", "⏎"],
            ["⇧", "Z", "X", "C", "V", "B", "N", "M", "⇧"],
            ["fn", "ctrl", "win", "alt", " ", "←", "↓", "→"]
        ]
        return VStack(spacing: 3) {
            ForEach(0..<rows.count, id: \.self) { rIdx in
                HStack(spacing: 3) {
                    ForEach(0..<rows[rIdx].count, id: \.self) { cIdx in
                        let label = rows[rIdx][cIdx]
                        if label == "PWR" {
                            Button {
                                guard !isConnecting else { return }
                                TapticEngineManager.shared.aiMacroFire()
                                if let host = activeHost {
                                    onWakeHost(host, .desktop)
                                } else {
                                    onOpenHalfSheet()
                                }
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(
                                            RadialGradient(
                                                colors: [
                                                    LapDuoTheme.emerald.opacity(pulsePower ? 0.52 : 0.28),
                                                    LapDuoTheme.surfaceElevated
                                                ],
                                                center: .center,
                                                startRadius: 2,
                                                endRadius: 24
                                            )
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .strokeBorder(LapDuoTheme.emerald.opacity(0.9), lineWidth: 1.0)
                                        )
                                        .shadow(color: LapDuoTheme.emerald.opacity(pulsePower ? 0.55 : 0.22), radius: 8)

                                    Image(systemName: "power")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(Color.white)
                                }
                            }
                            .buttonStyle(.plain)
                            .frame(minWidth: 36)
                        } else {
                            let isBacklitWave = isConnecting && rIdx <= max(0, session.wakeStepIndex)
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(red: 0.115, green: 0.118, blue: 0.128))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(
                                            isBacklitWave ? LapDuoTheme.emerald.opacity(0.32) : Color.white.opacity(0.05),
                                            lineWidth: 0.6
                                        )
                                )
                                .overlay(
                                    Text(label)
                                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(
                                            isBacklitWave ? Color.white.opacity(0.75) : Color.white.opacity(0.24)
                                        )
                                )
                                .frame(maxWidth: label == " " ? .infinity : .infinity)
                        }
                    }
                }
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(red: 0.062, green: 0.064, blue: 0.070))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 0.8))
        )
    }

    private var wakeLinearStepPill: some View {
        HStack(spacing: 8) {
            stepItem("寻址", step: 1)
            Text("→").foregroundStyle(Color.white.opacity(0.3))
            stepItem("P2P 打洞", step: 2)
            Text("→").foregroundStyle(Color.white.opacity(0.3))
            stepItem("画面同步", step: 3)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.78))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
        )
    }

    private func stepItem(_ title: String, step: Int) -> some View {
        let done = session.wakeStepIndex > step
        let active = session.wakeStepIndex == step
        return HStack(spacing: 4) {
            Text(done ? "✓" : (active ? "●" : "○"))
            Text(title)
        }
        .foregroundStyle(done ? LapDuoTheme.emerald : (active ? Color.white : Color.white.opacity(0.42)))
    }

    private static func clockString(for date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
