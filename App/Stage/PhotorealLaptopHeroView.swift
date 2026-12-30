import LapDuoCore
import SwiftUI

/// Photorealistic CNC Space-Black Studio Laptop Hero with live composited display glass:
/// - Renders the 2K Hasselblad-grade studio product image (`LaptopHeroPorcelain`) seamlessly feathered into warm porcelain `#EEEFE9`.
/// - Composites the live lock screen & cached last Windows desktop pixel-perfectly inside the real glass bezel (`24.05%, 14.30%, 51.72%, 52.18%`).
/// - Supports CoreMotion 3D tilt parallax + finger drag micro-tilt + strict per-part tap affordance:
///   * Tap real display glass or glowing circular Touch ID sensor -> wakes & zooms seamlessly into live PC desktop!
///   * Tap keyboard or trackpad areas -> subtle physical haptic & hint (never accidental full-screen wake!).
struct PhotorealLaptopHeroView: View {
    let activeHost: HostPairingPayload?
    let cachedSnapshot: UIImage?
    let livePulse: HostLivePulse?
    let isRemoteLocked: Bool
    let isWaking: Bool
    let flyInProgress: CGFloat
    let wakeStatusText: String
    let hostSwitchTilt: Double
    let gyroPitch: Double
    let gyroRoll: Double
    let isCompactCover: Bool

    var onWakeDesktop: () -> Void
    var onTapKeyboardSleep: () -> Void
    var onTapTrackpadSleep: () -> Void
    var onOpenQRScanner: () -> Void
    var onFocusNineDigitPair: () -> Void

    @State private var dragYaw: Double = 0
    @State private var dragPitch: Double = 0
    @State private var pulseTouchID = false

    var body: some View {
        GeometryReader { geo in
            // Preserve exact 4:3 geometry of `LaptopHeroPorcelain`.
            // On compact outer Duo screen / portrait, keep laptop comfortably framed without clipping corners.
            let isPortrait = geo.size.height >= geo.size.width
            let widthMultiplier: CGFloat = isCompactCover ? 1.04 : 1.16
            let heightMultiplier: CGFloat = isCompactCover ? 1.28 : 1.44
            let rigW = min(geo.size.width * widthMultiplier, geo.size.height * heightMultiplier)
            let rigH = rigW * 0.75

            let p = max(0.0, min(1.0, flyInProgress))
            let damp = Double(1.0 - p)
            let totalYaw = (gyroRoll + dragYaw + hostSwitchTilt) * damp
            let totalPitch = (-gyroPitch + dragPitch) * damp

            // Exact 1:1 fly-in math: zoom the real laptop display glass (`51.72%` of rigW) cleanly to 100% screen width
            // (zero horizontal over-zoom cropping!) and glide its center directly onto the target desktop stage center!
            let scrW = rigW * 0.5172
            let scrH = rigH * 0.5218
            let scrX = rigW * 0.2405
            let scrY = rigH * 0.1430
            let exactFitScale = geo.size.width / max(1.0, scrW)
            let targetZoomScale = min(2.15, max(1.45, exactFitScale))
            let currentScale = 1.0 + (targetZoomScale - 1.0) * p

            // Compute exact Y displacement so the zoomed display glass lands dead-center on the live desktop viewport
            let scrCenterRelY = (scrY + scrH * 0.5) - (rigH * 0.5)
            let scaledScrOffsetY = scrCenterRelY * currentScale
            let desiredCenterRelY: CGFloat = isCompactCover
                ? (isPortrait ? -geo.size.height * 0.04 : -geo.size.height * 0.02)
                : (isPortrait ? -geo.size.height * 0.16 : -geo.size.height * 0.12)
            let flyOffsetY = (desiredCenterRelY - scaledScrOffsetY) * p

            // Melt away the aluminum chassis & photo keyboard smoothly by p=0.55 so only the pure glass screen flies in!
            let chassisOpacity = Double(max(0.0, 1.0 - p * 1.85))

            ZStack {
                ZStack(alignment: .topLeading) {
                    // 1. Real Studio Hardware Photograph feathered seamlessly into warm porcelain canvas
                    Image("LaptopHeroPorcelain")
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(4.0 / 3.0, contentMode: .fit)
                        .frame(width: rigW, height: rigH)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.12),
                                    .init(color: .black, location: 0.88),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .opacity(chassisOpacity)
                        .allowsHitTesting(false)

                    // 2. Live Interactive Display Glass (mapped 1:1 to exact measured bezel coordinates)
                    liveDisplaySurface(width: scrW, height: scrH, flyProgress: p)
                        .frame(width: scrW, height: scrH)
                        .clipShape(RoundedRectangle(cornerRadius: max(1, scrW * 0.015 * (1.0 - p)), style: .continuous))
                        .offset(x: scrX, y: scrY)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if activeHost != nil {
                                TapticEngineManager.shared.trackpadPressDown()
                                onWakeDesktop()
                            } else {
                                onFocusNineDigitPair()
                            }
                        }

                    // 3. Breathing Emerald Touch ID Sensor Ring dead-center over the real circular Touch ID key
                    if activeHost != nil && !isWaking && p < 0.08 {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            onWakeDesktop()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color.clear)
                                    .frame(width: 30, height: 30)
                                Circle()
                                    .stroke(LapDuoTheme.emerald.opacity(pulseTouchID ? 0.95 : 0.45), lineWidth: 1.5)
                                    .frame(width: max(10, rigW * 0.019), height: max(10, rigW * 0.019))
                                    .shadow(color: LapDuoTheme.emerald.opacity(0.85), radius: pulseTouchID ? 6 : 3)
                                    .scaleEffect(pulseTouchID ? 1.12 : 0.94)
                            }
                        }
                        .buttonStyle(.plain)
                        .position(x: rigW * 0.7005, y: rigH * 0.6835)
                        .accessibilityLabel("Touch ID 电源键唤醒电脑")
                    }

                    // 4. Per-part tactile feedback zones (keyboard & trackpad do NOT accidentally wake!)
                    if !isWaking && p < 0.08 {
                        Color.clear
                            .frame(width: rigW * 0.41, height: rigH * 0.11)
                            .contentShape(Rectangle())
                            .offset(x: rigW * 0.26, y: rigH * 0.64)
                            .onTapGesture {
                                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                onTapKeyboardSleep()
                            }

                        Color.clear
                            .frame(width: rigW * 0.30, height: rigH * 0.11)
                            .contentShape(Rectangle())
                            .offset(x: rigW * 0.35, y: rigH * 0.75)
                            .onTapGesture {
                                TapticEngineManager.shared.scrollWheelTick()
                                onTapTrackpadSleep()
                            }
                    }
                }
                .frame(width: rigW, height: rigH)
                .scaleEffect(currentScale)
                .offset(y: flyOffsetY)
                .rotation3DEffect(
                    .degrees(totalYaw),
                    axis: (x: 0, y: 1, z: 0),
                    perspective: 0.42
                )
                .rotation3DEffect(
                    .degrees(totalPitch),
                    axis: (x: 1, y: 0, z: 0),
                    perspective: 0.42
                )
                .gesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { val in
                            guard !isWaking && p < 0.08 else { return }
                            let nx = max(-1.0, min(1.0, Double(val.translation.width) / 140.0))
                            let ny = max(-1.0, min(1.0, Double(val.translation.height) / 140.0))
                            withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.85)) {
                                dragYaw = nx * 9.0
                                dragPitch = -ny * 6.5
                            }
                        }
                        .onEnded { _ in
                            withAnimation(.spring(response: 0.52, dampingFraction: 0.74)) {
                                dragYaw = 0
                                dragPitch = 0
                            }
                        }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                pulseTouchID = true
            }
        }
    }

    // MARK: - Live Screen Glass Content (Standby Lock / First-Boot Pairing / Waking)

    @ViewBuilder
    private func liveDisplaySurface(width: CGFloat, height: CGFloat, flyProgress: CGFloat) -> some View {
        let wakingFactor = max(flyProgress, isWaking ? 0.85 : 0.0)
        ZStack {
            Color.black

            // Layer 1: Cached Real Windows Desktop — aspect-fit so portrait fly-in NEVER crops left/right edges!
            Group {
                if let snap = cachedSnapshot {
                    Image(uiImage: snap)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: width, height: height)
                } else {
                    synthesizedWorkstationWallpaper(width: width, height: height)
                }
            }
            .opacity(isRemoteLocked ? 0.16 : 1.0)
            .blur(radius: max(0.0, 4.2 * (1.0 - wakingFactor)))
            .scaleEffect(1.0 + 0.03 * (1.0 - wakingFactor))
            .animation(.easeInOut(duration: 0.35), value: isRemoteLocked)

            // Layer 2: Lock Screen Veil or First-Boot Onboarding inside the real laptop glass
            if let host = activeHost {
                VStack(spacing: 0) {
                    Spacer(minLength: height * 0.14)

                    if isRemoteLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: max(11, width * 0.055), weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.bottom, 4)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }

                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Text(Self.clockString(for: context.date))
                            .font(.system(size: max(20, width * 0.155), weight: .light, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .shadow(color: Color.black.opacity(0.45), radius: 8, x: 0, y: 3)
                    }

                    Text(isRemoteLocked
                         ? "已远程锁定 · \(host.hostName)"
                         : (livePulse?.activeApp.map { "\(host.hostName) · 正在运行 \($0)" } ?? host.hostName))
                        .font(.system(size: max(8.5, width * 0.031), weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                        .padding(.top, 3)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(isRemoteLocked ? LapDuoTheme.textSecondary : LapDuoTheme.emerald)
                            .frame(width: 5.5, height: 5.5)
                        Text(liveStatusPillText(for: host))
                            .font(.system(size: max(7.2, width * 0.027), weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.95))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.60))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7))
                    )
                    .padding(.top, max(6, height * 0.05))

                    Spacer()

                    Text(isRemoteLocked ? "[ 轻触屏幕解锁并进入桌面 ]" : "[ 轻触屏幕直接进入桌面 ]")
                        .font(.system(size: max(7.0, width * 0.027), weight: .regular, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .padding(.bottom, max(6, height * 0.045))
                }
                .padding(.horizontal, 8)
                .frame(width: width, height: height)
                .background(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(isRemoteLocked ? 0.52 : 0.22),
                            Color.black.opacity(isRemoteLocked ? 0.86 : 0.62)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .opacity(Double(max(0.0, 1.0 - wakingFactor * 1.8)))
                .offset(y: -18 * wakingFactor)
            } else {
                firstBootInsideScreen(width: width, height: height)
            }

            // Layer 3: Shifting Diagonal Studio Glass Reflection
            LinearGradient(
                colors: [
                    Color.white.opacity(Double(0.09 * (1.0 - wakingFactor))),
                    Color.white.opacity(Double(0.02 * (1.0 - wakingFactor))),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .center
            )
            .allowsHitTesting(false)

            // Layer 4: Authentic Hardware Top Camera Notch (dissolves cleanly as you fly into desktop)
            VStack {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 4,
                    bottomTrailingRadius: 4,
                    topTrailingRadius: 0
                )
                .fill(Color(red: 0.02, green: 0.024, blue: 0.03))
                .frame(width: width * 0.115, height: max(5, height * 0.042))
                .opacity(Double(max(0.0, 1.0 - wakingFactor * 1.5)))
                Spacer()
            }
            .allowsHitTesting(false)
        }
    }

    private func liveStatusPillText(for host: HostPairingPayload) -> String {
        if isRemoteLocked {
            return "\(host.formattedDeviceCode) · 已锁屏"
        }
        if let pulse = livePulse, pulse.isOnline {
            if let cpu = pulse.cpuPercent, let mem = pulse.memPercent {
                return "实时在线 · CPU \(cpu)% · 内存 \(mem)%"
            }
            return "实时在线 · \(host.formattedDeviceCode)"
        }
        return "\(host.formattedDeviceCode) · 免密直连"
    }

    private func firstBootInsideScreen(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: max(6, height * 0.045)) {
            Spacer(minLength: height * 0.14)

            Text("你好 · 折本")
                .font(.system(size: max(18, width * 0.088), weight: .light))
                .foregroundStyle(Color.white)

            Text("绑定电脑端 9 位识别码，永久免密唤醒")
                .font(.system(size: max(8.5, width * 0.03), weight: .regular))
                .foregroundStyle(Color.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    onOpenQRScanner()
                } label: {
                    Text("扫码秒绑")
                        .font(.system(size: max(9, width * 0.034), weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                    onFocusNineDigitPair()
                } label: {
                    Text("输入识别码 ↗")
                        .font(.system(size: max(9, width * 0.034), weight: .semibold))
                        .foregroundStyle(LapDuoTheme.porcelainInk)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .frame(width: width, height: height)
        .background(Color.black.opacity(0.68))
    }

    private func synthesizedWorkstationWallpaper(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.063, green: 0.078, blue: 0.114),
                    Color(red: 0.082, green: 0.094, blue: 0.133),
                    Color(red: 0.086, green: 0.094, blue: 0.125)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.29, green: 0.49, blue: 0.83).opacity(0.35), Color.clear],
                center: UnitPoint(x: 0.24, y: 0.28),
                startRadius: 4,
                endRadius: width * 0.65
            )
            RadialGradient(
                colors: [LapDuoTheme.emerald.opacity(0.22), Color.clear],
                center: UnitPoint(x: 0.78, y: 0.68),
                startRadius: 4,
                endRadius: width * 0.55
            )
            // Subtle ghosted IDE silhouette so even before first connection the screen feels alive
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(red: 0.075, green: 0.086, blue: 0.118).opacity(0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
                )
                .padding(.horizontal, width * 0.06)
                .padding(.top, height * 0.10)
                .padding(.bottom, height * 0.12)
        }
    }

    private static func clockString(for date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
