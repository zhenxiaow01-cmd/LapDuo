import LapDuoCore
import SwiftUI

/// v9 Photorealistic Studio Launch & Control Hub for 折本 LapDuo 2.0:
/// - Warm alabaster porcelain studio (`#E8E9E4 → #F3F4EF`, aligned with WorkBuddy × 理想汽车 on UI Notes).
/// - Two-line hardware header with inline multi-host tab switcher + single right-aligned latency metric (`12 ms`).
/// - Real 2K CNC Space-Black Laptop Hero (`PhotorealLaptopHeroView`) with CoreMotion 3D tilt, live lock screen & cached desktop,
///   breathing Touch ID ring, and seamless 1:1 zoom fly-in straight into the live PC desktop.
/// - 4 Xiaomi-Auto-style circular quick actions (`进入桌面`, `直进终端`, `传剪贴板`, `远程锁屏`).
/// - Draggable pure-white frosted Bottom Half-Sheet (elevates the real laptop smoothly when opened!) with 2×2 Bento cards,
///   9-digit quick pairing, and tactile/foldable preferences.
struct ConnectionHubView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?
    let safeInsets: EdgeInsets
    let flyInProgress: CGFloat
    @Binding var selectedHostIndex: Int
    var onOpenWeChatInbox: () -> Void

    @ObservedObject private var wxNotify = WeChatNotificationManager.shared
    @StateObject private var gyro = GyroParallaxMotion()

    @State private var isSheetExpanded = false
    @State private var sheetDragOffset: CGFloat = 0
    @State private var isRemoteLockedPreview = false
    @State private var hostSwitchTilt: Double = 0
    @State private var microToast: String?
    @State private var showQRScanner = false
    @State private var showAdvancedDirectIP = false
    @State private var showSlowConnectPill = false
    @State private var slowConnectPillTask: Task<Void, Never>?
    @State private var deviceIDInput: String = ""
    @State private var permanentPasswordInput: String = ""
    @State private var directHostInput: String = ""
    @State private var directPortInput: String = "9480"
    @FocusState private var isNineDigitFieldFocused: Bool

    private var activeHost: HostPairingPayload? {
        guard !settings.savedHosts.isEmpty else { return nil }
        let idx = min(max(0, selectedHostIndex), settings.savedHosts.count - 1)
        return settings.savedHosts[idx]
    }

    private var isConnecting: Bool {
        if case .connecting = session.state { return true }
        return false
    }

    private var isTransitioning: Bool {
        isConnecting || flyInProgress > 0.02
    }

    var body: some View {
        GeometryReader { geo in
            let isCompactCover = posture == .coverCompact || min(geo.size.width, geo.size.height) < 500
            let sheetExpandedH = min(isCompactCover ? 400 : 468, max(320, geo.size.height * (isCompactCover ? 0.62 : 0.56)))
            let sheetPeekH: CGFloat = (isCompactCover ? 52 : 62) + min(20, safeInsets.bottom * 0.45)
            let collapsedOffset = max(0, sheetExpandedH - sheetPeekH)
            let rawOffset = (isSheetExpanded ? 0 : collapsedOffset) + sheetDragOffset
            let clampedOffset = min(collapsedOffset + 24, max(-12, rawOffset))
            let openProgress = collapsedOffset > 1 ? max(0, min(1, 1 - clampedOffset / collapsedOffset)) : 0
            let p = max(0.0, min(1.0, flyInProgress))

            ZStack(alignment: .bottom) {
                // 1. Seamless Warm Porcelain Studio Backdrop (full edge-to-edge bleed)
                LinearGradient(
                    colors: [LapDuoTheme.porcelainTop, LapDuoTheme.porcelainMid, LapDuoTheme.porcelainBot],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                // 2. Cinema Dark Transition Veil (cross-fades porcelain -> pure graphite during 1:1 fly-in!)
                LapDuoTheme.canvasBg
                    .ignoresSafeArea()
                    .opacity(Double(min(0.98, p * 1.15)))
                    .allowsHitTesting(false)

                // 3. Main Vertical Stage (Header + Photorealistic Laptop + 4-Circle Dock)
                VStack(spacing: 0) {
                    hardwareTopHeader(isCompactCover: isCompactCover)
                        .padding(.leading, max(isCompactCover ? 16 : 22, safeInsets.leading + 14))
                        .padding(.trailing, max(isCompactCover ? 16 : 22, safeInsets.trailing + 14))
                        .padding(.top, max(isCompactCover ? 10 : 14, safeInsets.top + 8))
                        .opacity(Double(max(0.0, 1.0 - p * 2.2)))
                        .offset(y: -22 * p)

                    if case .failed(let msg) = session.state, p < 0.1 {
                        errorPill(msg)
                            .padding(.horizontal, max(16, safeInsets.trailing + 12))
                            .padding(.top, 8)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    // Photorealistic Laptop Hero Stage (glides up when Half-Sheet opens; flies 1:1 into desktop on wake!)
                    let _ = session.snapshotRevision
                    let currentPulse = activeHost.flatMap { session.hostPulses[$0.id] }
                    PhotorealLaptopHeroView(
                        activeHost: activeHost,
                        cachedSnapshot: activeHost.flatMap { session.lastSnapshot(for: $0) },
                        livePulse: currentPulse,
                        isRemoteLocked: isRemoteLockedPreview,
                        isWaking: isConnecting,
                        flyInProgress: p,
                        wakeStatusText: currentWakeText,
                        hostSwitchTilt: hostSwitchTilt,
                        gyroPitch: gyro.pitchDegrees,
                        gyroRoll: gyro.rollDegrees,
                        isCompactCover: isCompactCover,
                        onWakeDesktop: { wakeActiveHost(mode: .desktop) },
                        onTapKeyboardSleep: { flashToast("键盘休眠中 · 轻触屏幕或 Touch ID 唤醒") },
                        onTapTrackpadSleep: { flashToast("触控板休眠中 · 点屏幕或「进入桌面」唤醒") },
                        onOpenQRScanner: { showQRScanner = true },
                        onFocusNineDigitPair: { openHalfSheetAndFocusPair() }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(1.0 - openProgress * (isCompactCover ? 0.16 : 0.22) * (1.0 - p))
                    .offset(y: -openProgress * min(isCompactCover ? 62 : 92, geo.size.height * 0.10) * (1.0 - p))

                    // 4 Xiaomi-Auto Circular Quick Controls
                    quickActionDock(isCompactCover: isCompactCover)
                        .padding(.horizontal, isCompactCover ? 14 : 24)
                        .padding(.bottom, sheetPeekH + (isCompactCover ? 10 : 20))
                        .opacity(Double(max(0.0, (1.0 - openProgress * 2.2) * (1.0 - p * 2.4))))
                        .offset(y: openProgress * 24 + p * 38)
                        .allowsHitTesting(!isTransitioning && !isSheetExpanded)
                }

                // 4. Refined Lower-Third Connecting Pill (only appears if connect takes > 0.38s; zero harsh laser line across desktop!)
                if isConnecting && showSlowConnectPill {
                    wakingStepOverlay(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                // 5. Micro Toast Feedback
                if let toast = microToast, !isTransitioning {
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(LapDuoTheme.porcelainInk.opacity(0.92)))
                        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 6)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, max(72, safeInsets.top + 56))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .allowsHitTesting(false)
                }

                // 6. Draggable Pure-White Frosted Bottom Half-Sheet (WorkBuddy / 灵光 Ergonomics)
                if !isTransitioning {
                    bottomHalfSheet(
                        expandedHeight: sheetExpandedH,
                        collapsedOffset: collapsedOffset,
                        currentOffset: clampedOffset,
                        isCompactCover: isCompactCover
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .onAppear {
            gyro.start()
            if let host = activeHost {
                session.refreshLivePulse(for: host)
            }
        }
        .onChange(of: selectedHostIndex) { _, _ in
            if let host = activeHost {
                session.refreshLivePulse(for: host)
            }
        }
        .onDisappear {
            gyro.stop()
            slowConnectPillTask?.cancel()
            slowConnectPillTask = nil
        }
        .onChange(of: isConnecting) { _, connecting in
            slowConnectPillTask?.cancel()
            slowConnectPillTask = nil
            if connecting {
                showSlowConnectPill = false
                slowConnectPillTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 380_000_000)
                    guard !Task.isCancelled, isConnecting else { return }
                    withAnimation(.easeOut(duration: 0.24)) {
                        showSlowConnectPill = true
                    }
                }
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    showSlowConnectPill = false
                }
            }
        }
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet { payload in
                if payload.hasNineDigitID {
                    deviceIDInput = payload.formattedDeviceCode
                }
                permanentPasswordInput = payload.pin
                settings.upsertHost(payload)
                selectedHostIndex = 0
                isSheetExpanded = false
                session.connect(
                    payload: payload,
                    preferTailscale: false,
                    fps: settings.streamFPS,
                    quality: settings.streamQuality,
                    preset: settings.qualityPreset
                )
            }
        }
    }

    // MARK: - 1. Top Two-Line Hardware Header + Right Tabular Metric

    private func hardwareTopHeader(isCompactCover: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: isCompactCover ? 4 : 6) {
                if settings.savedHosts.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("折本")
                            .font(.system(size: isCompactCover ? 19 : 22, weight: .semibold))
                            .foregroundStyle(LapDuoTheme.porcelainInk)
                        Text("LAPDUO")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .tracking(1.5)
                            .foregroundStyle(LapDuoTheme.porcelainSoft)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(Array(settings.savedHosts.enumerated()), id: \.element.id) { idx, host in
                                let isSelected = idx == min(selectedHostIndex, settings.savedHosts.count - 1)
                                Button {
                                    guard !isSelected else { return }
                                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                    let dir: Double = idx > selectedHostIndex ? 9.5 : -9.5
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                                        selectedHostIndex = idx
                                        isRemoteLockedPreview = false
                                        hostSwitchTilt = dir
                                    }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 220_000_000)
                                        withAnimation(.spring(response: 0.5, dampingFraction: 0.76)) {
                                            hostSwitchTilt = 0
                                        }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(host.hostName)
                                            .font(.system(size: isCompactCover ? 16 : 20, weight: .semibold))
                                            .foregroundStyle(isSelected ? LapDuoTheme.porcelainInk : LapDuoTheme.porcelainInk.opacity(0.32))
                                            .lineLimit(1)

                                        Capsule()
                                            .fill(isSelected ? LapDuoTheme.porcelainInk : Color.clear)
                                            .frame(width: 18, height: 2)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(isRemoteLockedPreview ? LapDuoTheme.porcelainSoft : LapDuoTheme.emerald)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: isRemoteLockedPreview ? Color.clear : LapDuoTheme.emerald.opacity(0.45), radius: 4)

                    if let host = activeHost {
                        let pulse = session.hostPulses[host.id]
                        Text(isRemoteLockedPreview
                             ? "已锁定 · \(host.formattedDeviceCode)"
                             : (pulse?.isOnline == true
                                ? "实况在线 · \(pulse?.activeApp ?? host.formattedDeviceCode)"
                                : "P2P 免密就绪 · \(host.formattedDeviceCode)"))
                            .font(.system(size: isCompactCover ? 10.5 : 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(LapDuoTheme.porcelainSoft)
                            .lineLimit(1)
                    } else {
                        Text("尚未绑定主力电脑 · 扫码或输 9 位码")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LapDuoTheme.porcelainSoft)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 6)

            // Right single hero metric + subtle WeChat notification bell + live workstation pulse refresh trigger
            HStack(spacing: 7) {
                Button {
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                    onOpenWeChatInbox()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: settings.wechatNotificationsEnabled ? "message.badge.filled.fill" : "message")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(settings.wechatNotificationsEnabled ? LapDuoTheme.emeraldDeep : LapDuoTheme.porcelainSoft)
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(LapDuoTheme.porcelainCard)
                                    .overlay(Circle().strokeBorder(LapDuoTheme.porcelainLine, lineWidth: 0.7))
                            )
                        if wxNotify.unreadCount > 0 {
                            Text("\(min(99, wxNotify.unreadCount))")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(Capsule().fill(LapDuoTheme.emerald))
                                .offset(x: 4, y: -4)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("电脑微信消息通知")

                if let host = activeHost {
                    Button {
                        TapticEngineManager.shared.mechKeyPress(isModifier: false)
                        session.refreshLivePulse(for: host)
                        flashToast("正在刷新电脑实况画面与负载...")
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LapDuoTheme.porcelainSoft)
                            .rotationEffect(.degrees(session.isRefreshingLivePulse ? 360 : 0))
                            .animation(
                                session.isRefreshingLivePulse
                                    ? .linear(duration: 0.85).repeatForever(autoreverses: false)
                                    : .default,
                                value: session.isRefreshingLivePulse
                            )
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(LapDuoTheme.porcelainCard)
                                    .overlay(Circle().strokeBorder(LapDuoTheme.porcelainLine, lineWidth: 0.7))
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新电脑实况预览")
                }

                VStack(alignment: .trailing, spacing: 2) {
                    if session.hasMeasuredLatency {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(max(1, session.latencyMs))")
                                .font(.system(size: isCompactCover ? 19 : 25, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(LapDuoTheme.porcelainInk)
                            Text("ms")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(LapDuoTheme.porcelainSoft)
                        }
                    } else {
                        Text(activeHost == nil ? "待绑定" : "就绪")
                            .font(.system(size: isCompactCover ? 16 : 20, weight: .semibold))
                            .foregroundStyle(LapDuoTheme.porcelainInk)
                    }
                    Text(postureTagText(isCompactCover: isCompactCover))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.emeraldDeep)
                }
            }
        }
    }

    private func postureTagText(isCompactCover: Bool) -> String {
        if isCompactCover {
            return "外屏 · 触控"
        }
        if let deg = hingeDegrees {
            return "P2P · \(Int(deg.rounded()))°"
        }
        return "UDP P2P 直连"
    }

    // MARK: - 2. Xiaomi-Auto 4-Circle Quick-Control Dock

    private func quickActionDock(isCompactCover: Bool) -> some View {
        VStack(spacing: isCompactCover ? 8 : 12) {
            Text(activeHost == nil
                 ? "点击上方电脑屏幕绑定你的第一台电脑"
                 : (isCompactCover ? "点电脑屏幕一镜到底进入 · 桌面支持全屏直触" : "轻倾机身感受视差 · 点真实屏幕或 Touch ID 无缝入屏"))
                .font(.system(size: isCompactCover ? 10 : 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(LapDuoTheme.porcelainInk.opacity(0.45))
                .lineLimit(1)
                .minimumScaleFactor(0.80)

            HStack(spacing: 0) {
                quickCircleButton(
                    icon: "display",
                    title: "进入桌面",
                    isPrimary: true,
                    isToggled: false,
                    isCompactCover: isCompactCover
                ) {
                    if activeHost != nil {
                        wakeActiveHost(mode: .desktop)
                    } else {
                        openHalfSheetAndFocusPair()
                    }
                }

                quickCircleButton(
                    icon: "terminal",
                    title: "直进终端",
                    isPrimary: false,
                    isToggled: false,
                    isCompactCover: isCompactCover
                ) {
                    if activeHost != nil {
                        wakeActiveHost(mode: .terminal)
                    } else {
                        openHalfSheetAndFocusPair()
                    }
                }

                quickCircleButton(
                    icon: "doc.on.clipboard",
                    title: "传剪贴板",
                    isPrimary: false,
                    isToggled: false,
                    isCompactCover: isCompactCover
                ) {
                    guard let host = activeHost else {
                        openHalfSheetAndFocusPair()
                        return
                    }
                    let text = UIPasteboard.general.string ?? ""
                    if text.isEmpty {
                        flashToast("手机剪贴板为空")
                    } else {
                        flashToast("正在推送剪贴板至 \(host.hostName)...")
                        session.connect(
                            payload: host,
                            preferTailscale: false,
                            fps: settings.streamFPS,
                            quality: settings.streamQuality,
                            preset: settings.qualityPreset,
                            initialMode: .desktop,
                            onConnectedAction: {
                                session.pushLocalClipboardToHost()
                            }
                        )
                    }
                }

                quickCircleButton(
                    icon: isRemoteLockedPreview ? "lock.fill" : "lock",
                    title: isRemoteLockedPreview ? "已锁屏" : "远程锁屏",
                    isPrimary: false,
                    isToggled: isRemoteLockedPreview,
                    isCompactCover: isCompactCover
                ) {
                    guard let host = activeHost else {
                        openHalfSheetAndFocusPair()
                        return
                    }
                    flashToast("正在远程锁定 \(host.hostName)...")
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        isRemoteLockedPreview = true
                    }
                    session.connect(
                        payload: host,
                        preferTailscale: false,
                        fps: settings.streamFPS,
                        quality: settings.streamQuality,
                        preset: settings.qualityPreset,
                        initialMode: .desktop,
                        onConnectedAction: {
                            session.sendRemoteLockScreen()
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                session.disconnect()
                            }
                        }
                    )
                }
            }
        }
    }

    private func quickCircleButton(
        icon: String,
        title: String,
        isPrimary: Bool,
        isToggled: Bool,
        isCompactCover: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let filledDark = isPrimary || isToggled
        let circleSize: CGFloat = isCompactCover ? 48 : 58

        return Button {
            TapticEngineManager.shared.trackpadPressDown()
            action()
        } label: {
            VStack(spacing: isCompactCover ? 6 : 8) {
                ZStack {
                    Circle()
                        .fill(filledDark ? LapDuoTheme.porcelainInk : LapDuoTheme.porcelainCard)
                        .frame(width: circleSize, height: circleSize)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    filledDark ? Color.clear : LapDuoTheme.porcelainLine,
                                    lineWidth: 0.8
                                )
                        )
                        .shadow(
                            color: filledDark
                                ? LapDuoTheme.porcelainInk.opacity(0.24)
                                : LapDuoTheme.porcelainShadow,
                            radius: filledDark ? 14 : 10,
                            x: 0,
                            y: filledDark ? 7 : 5
                        )

                    Image(systemName: icon)
                        .font(.system(size: isCompactCover ? 17 : 20, weight: .medium))
                        .foregroundStyle(
                            isToggled ? LapDuoTheme.emerald : (isPrimary ? Color.white : LapDuoTheme.porcelainInk)
                        )
                }

                Text(title)
                    .font(.system(size: isCompactCover ? 11 : 12, weight: isPrimary ? .semibold : .medium))
                    .foregroundStyle(isPrimary ? LapDuoTheme.porcelainInk : LapDuoTheme.porcelainSoft)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. Draggable Pure-White Frosted Bottom Half-Sheet (WorkBuddy / 灵光)

    private func bottomHalfSheet(
        expandedHeight: CGFloat,
        collapsedOffset: CGFloat,
        currentOffset: CGFloat,
        isCompactCover: Bool
    ) -> some View {
        VStack(spacing: 0) {
            // Grabber Handle + Peek Header
            VStack(spacing: 8) {
                Capsule()
                    .fill(LapDuoTheme.porcelainInk.opacity(0.16))
                    .frame(width: 40, height: 4)
                    .padding(.top, 10)

                HStack {
                    Text("设备状态 · 配对与手感调校")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LapDuoTheme.porcelainInk)
                    Spacer()
                    Text(isSheetExpanded ? "下拉收起 ▾" : "上拉展开 ▴")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(LapDuoTheme.porcelainSoft)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                withAnimation(.spring(response: 0.48, dampingFraction: 0.84)) {
                    isSheetExpanded.toggle()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { val in
                        sheetDragOffset = val.translation.height
                    }
                    .onEnded { val in
                        let velocity = val.predictedEndTranslation.height - val.translation.height
                        let shouldOpen: Bool
                        if isSheetExpanded {
                            shouldOpen = !(val.translation.height > 65 || velocity > 160)
                        } else {
                            shouldOpen = (val.translation.height < -55 || velocity < -150)
                        }
                        withAnimation(.spring(response: 0.46, dampingFraction: 0.84)) {
                            isSheetExpanded = shouldOpen
                            sheetDragOffset = 0
                        }
                    }
            )

            // Sheet Body (Scrollable 2×2 Bento + 9-Digit Pair + Tactile Preferences)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    // 2x2 Bento Grid
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        bentoTile(
                            kicker: "传输引擎",
                            value: "UDP P2P 直连",
                            subtitle: "5G / Wi-Fi 自动穿透",
                            accentEmerald: true
                        ) {
                            flashToast("优先局域网/国内 UDP P2P，极端防火墙自动回退中继")
                        }

                        bentoTile(
                            kicker: "画面编解码",
                            value: "120Hz HEVC / LDF2",
                            subtitle: "局域网硬解 · 跨网增量",
                            accentEmerald: false
                        ) {
                            flashToast("局域网自动 120fps 硬解，跨网自动 LDF2 脏矩形")
                        }

                        bentoTile(
                            kicker: "绑定新主机",
                            value: "扫码秒绑 ↗",
                            subtitle: "绑定一次，永久免密",
                            accentEmerald: false
                        ) {
                            showQRScanner = true
                        }

                        bentoTile(
                            kicker: "本地体验",
                            value: "离线交互沙盒",
                            subtitle: "无电脑试半折叠键鼠",
                            accentEmerald: false
                        ) {
                            TapticEngineManager.shared.aiMacroFire()
                            isSheetExpanded = false
                            session.startInteractiveSandbox()
                        }
                    }

                    // 9-Digit Quick Pair Input Bar
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Text("#")
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.porcelainSoft)
                                TextField("输入 9 位识别码（如 554 310 076）", text: $deviceIDInput)
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.porcelainInk)
                                    .keyboardType(.numberPad)
                                    .focused($isNineDigitFieldFocused)
                                    .onChange(of: deviceIDInput) { _, newValue in
                                        let formatted = DeviceIDHelper.formatDisplay(newValue)
                                        if formatted != newValue {
                                            deviceIDInput = formatted
                                        }
                                    }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(LapDuoTheme.porcelainSubCard)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .strokeBorder(LapDuoTheme.porcelainLineStrong, lineWidth: 0.8)
                                    )
                            )

                            Button {
                                connectByNineDigitCode()
                            } label: {
                                Text("直连 ↗")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 16)
                                    .frame(height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(LapDuoTheme.porcelainInk)
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        if !deviceIDInput.isEmpty {
                            TextField("长期访问密码（电脑端未设密可留空）", text: $permanentPasswordInput)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(LapDuoTheme.porcelainInk)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(LapDuoTheme.porcelainSubCard)
                                )
                        }
                    }

                    // Tactile & Foldable Preferences Grouped Card
                    VStack(spacing: 0) {
                        HStack {
                            Text("Taptic 机械轴震感")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(LapDuoTheme.porcelainInk)
                            Spacer()
                            Picker("", selection: $settings.hapticProfile) {
                                ForEach(HapticIntensityProfile.allCases, id: \.self) { profile in
                                    Text(profile.title).tag(profile)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(LapDuoTheme.porcelainInk)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)

                        Divider().overlay(LapDuoTheme.porcelainLine)

                        VStack(spacing: 4) {
                            HStack {
                                Text("触控板指针速度")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(LapDuoTheme.porcelainInk)
                                Spacer()
                                Text(String(format: "%.2fx", settings.trackpadSensitivity))
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.porcelainInk)
                            }
                            Slider(value: $settings.trackpadSensitivity, in: 0.6...2.2, step: 0.05)
                                .tint(LapDuoTheme.porcelainInk)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)

                        Divider().overlay(LapDuoTheme.porcelainLine)

                        HStack {
                            Text("跨网画质策略")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(LapDuoTheme.porcelainInk)
                            Spacer()
                            Picker("", selection: $settings.qualityPreset) {
                                ForEach(StreamQualityPreset.allCases, id: \.self) { preset in
                                    Text(preset.title).tag(preset)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(LapDuoTheme.porcelainInk)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)

                        Divider().overlay(LapDuoTheme.porcelainLine)

                        Toggle(isOn: $settings.preferLaptopSplitWhenFlat) {
                            Text("180° 展开仍保持上下分屏")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(LapDuoTheme.porcelainInk)
                        }
                        .tint(LapDuoTheme.emerald)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)

                        if let host = activeHost {
                            Divider().overlay(LapDuoTheme.porcelainLine)
                            HStack {
                                Text("移除当前绑定主机（\(host.hostName)）")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(LapDuoTheme.crimson)
                                Spacer()
                                Button("移除") {
                                    settings.removeHost(host)
                                    selectedHostIndex = 0
                                    flashToast("已移除 \(host.hostName)")
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LapDuoTheme.crimson)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }

                        Divider().overlay(LapDuoTheme.porcelainLine)

                        DisclosureGroup(isExpanded: $showAdvancedDirectIP) {
                            VStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    TextField("IP / 隧道地址", text: $directHostInput)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(LapDuoTheme.porcelainInk)
                                        .autocorrectionDisabled()
                                        .textInputAutocapitalization(.never)
                                        .padding(.horizontal, 10)
                                        .frame(height: 36)
                                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white))

                                    TextField("9480", text: $directPortInput)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(LapDuoTheme.porcelainInk)
                                        .keyboardType(.numberPad)
                                        .frame(width: 64, height: 36)
                                        .padding(.horizontal, 8)
                                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white))

                                    Button("连接") {
                                        connectManualIP()
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(LapDuoTheme.porcelainInk))
                                }
                            }
                            .padding(.top, 8)
                        } label: {
                            Text("高级 · 手动 IP / 隧道直连")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(LapDuoTheme.porcelainSoft)
                        }
                        .tint(LapDuoTheme.porcelainSoft)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(LapDuoTheme.porcelainSubCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(LapDuoTheme.porcelainLine, lineWidth: 0.7)
                            )
                    )
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 26)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: expandedHeight, alignment: .top)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 28,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 28,
                style: .continuous
            )
            .fill(LapDuoTheme.porcelainCard.opacity(0.96))
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: 28,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 28,
                    style: .continuous
                )
                .strokeBorder(LapDuoTheme.porcelainLine, lineWidth: 0.8)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 22, x: 0, y: -8)
        )
        .padding(.horizontal, 8)
        .offset(y: currentOffset)
    }

    private func bentoTile(
        kicker: String,
        value: String,
        subtitle: String,
        accentEmerald: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            TapticEngineManager.shared.mechKeyPress(isModifier: false)
            action()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(kicker)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(LapDuoTheme.porcelainSoft)
                Text(value)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(accentEmerald ? LapDuoTheme.emeraldDeep : LapDuoTheme.porcelainInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LapDuoTheme.porcelainMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LapDuoTheme.porcelainSubCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(LapDuoTheme.porcelainLine, lineWidth: 0.6)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Refined Lower-Third Waking Pill (Non-Intrusive, Never Cuts Across Desktop)

    private func wakingStepOverlay(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                wakeStepTag("寻址", step: 1)
                Text("→").foregroundStyle(Color.white.opacity(0.3))
                wakeStepTag("P2P 直连", step: 2)
                Text("→").foregroundStyle(Color.white.opacity(0.3))
                wakeStepTag("画面同步", step: 3)
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                Capsule()
                    .fill(Color(red: 0.086, green: 0.090, blue: 0.098).opacity(0.86))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            )

            Button("取消连接") {
                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                session.disconnect()
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.72))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.10)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, max(44, safeInsets.bottom + 36))
    }

    private func wakeStepTag(_ label: String, step: Int) -> some View {
        let done = session.wakeStepIndex > step
        let active = session.wakeStepIndex == step
        return HStack(spacing: 4) {
            Text(done ? "✓" : (active ? "●" : "○"))
            Text(label)
        }
        .foregroundStyle(done ? LapDuoTheme.emerald : (active ? Color.white : Color.white.opacity(0.45)))
    }

    private func errorPill(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(LapDuoTheme.crimson)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LapDuoTheme.porcelainInk)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LapDuoTheme.crimson.opacity(0.35), lineWidth: 0.9)
                )
        )
    }

    // MARK: - Actions

    private var currentWakeText: String {
        if case .connecting(let msg) = session.state { return msg }
        return ""
    }

    private func wakeActiveHost(mode: UpperStageMode) {
        guard let host = activeHost else {
            openHalfSheetAndFocusPair()
            return
        }
        isRemoteLockedPreview = false
        withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
            isSheetExpanded = false
        }
        session.connect(
            payload: host,
            preferTailscale: false,
            fps: settings.streamFPS,
            quality: settings.streamQuality,
            preset: settings.qualityPreset,
            initialMode: mode
        )
    }

    private func openHalfSheetAndFocusPair() {
        withAnimation(.spring(response: 0.46, dampingFraction: 0.84)) {
            isSheetExpanded = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            isNineDigitFieldFocused = true
        }
    }

    private func connectByNineDigitCode() {
        let normalized = DeviceIDHelper.normalize(deviceIDInput)
        guard normalized.count == 9 else {
            flashToast("请输入完整的 9 位电脑识别码")
            return
        }
        isNineDigitFieldFocused = false
        let existing = settings.savedHosts.first { $0.deviceCode == normalized }
        var payload = existing ?? HostPairingPayload(
            hostName: "电脑 \(DeviceIDHelper.formatDisplay(normalized))",
            host: "",
            port: 9480,
            deviceCode: normalized,
            pin: permanentPasswordInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let enteredPwd = permanentPasswordInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !enteredPwd.isEmpty {
            payload.pin = enteredPwd
        }
        settings.upsertHost(payload)
        selectedHostIndex = 0
        withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
            isSheetExpanded = false
        }
        session.connect(payload: payload, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality, preset: settings.qualityPreset)
    }

    private func connectManualIP() {
        let trimmed = directHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let port = Int(directPortInput) ?? 9480
        let payload: HostPairingPayload
        if trimmed.hasPrefix("wss://") || trimmed.hasPrefix("ws://") {
            payload = HostPairingPayload(hostName: "云隧道主机", host: "", publicWssUrl: trimmed, port: port, pin: permanentPasswordInput)
        } else {
            payload = HostPairingPayload(hostName: trimmed, host: trimmed, port: port, pin: permanentPasswordInput)
        }
        settings.upsertHost(payload)
        selectedHostIndex = 0
        isSheetExpanded = false
        session.connect(payload: payload, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality, preset: settings.qualityPreset)
    }

    private func flashToast(_ text: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            microToast = text
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if microToast == text {
                withAnimation(.easeOut(duration: 0.25)) {
                    microToast = nil
                }
            }
        }
    }
}

/// Compact modal sheet for Half-Fold Standby mode so user can switch hosts, pair a new 9-digit code,
/// scan QR, or adjust Taptic settings while keeping the half-folded laptop posture unobstructed.
struct HalfFoldControlModalSheet: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    @Binding var selectedHostIndex: Int
    @Environment(\.dismiss) private var dismiss

    @State private var deviceIDInput = ""
    @State private var showQRScanner = false

    var body: some View {
        NavigationStack {
            List {
                if !settings.savedHosts.isEmpty {
                    Section("已绑定主机") {
                        ForEach(Array(settings.savedHosts.enumerated()), id: \.element.id) { idx, host in
                            Button {
                                selectedHostIndex = idx
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(host.hostName)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(LapDuoTheme.textPrimary)
                                        Text(host.formattedDeviceCode)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(LapDuoTheme.textSecondary)
                                    }
                                    Spacer()
                                    if idx == min(selectedHostIndex, settings.savedHosts.count - 1) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(LapDuoTheme.emerald)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("绑定新电脑") {
                    HStack {
                        TextField("输入 9 位识别码", text: $deviceIDInput)
                            .keyboardType(.numberPad)
                            .font(.system(size: 14, design: .monospaced))
                            .onChange(of: deviceIDInput) { _, val in
                                let f = DeviceIDHelper.formatDisplay(val)
                                if f != val { deviceIDInput = f }
                            }
                        Button("直连") {
                            let code = DeviceIDHelper.normalize(deviceIDInput)
                            guard code.count == 9 else { return }
                            let p = HostPairingPayload(hostName: "电脑 \(DeviceIDHelper.formatDisplay(code))", host: "", port: 9480, deviceCode: code, pin: "")
                            settings.upsertHost(p)
                            selectedHostIndex = 0
                            dismiss()
                            session.connect(payload: p, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality)
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(LapDuoTheme.emerald)
                    }

                    Button {
                        showQRScanner = true
                    } label: {
                        Label("扫码秒绑主机", systemImage: "qrcode.viewfinder")
                    }

                    Button {
                        dismiss()
                        session.startInteractiveSandbox()
                    } label: {
                        Label("离线交互沙盒演示", systemImage: "sparkles")
                    }
                }

                Section("硬件手感") {
                    Picker("Taptic 机械震感", selection: $settings.hapticProfile) {
                        ForEach(HapticIntensityProfile.allCases, id: \.self) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    Toggle("180° 展开保持上下分屏", isOn: $settings.preferLaptopSplitWhenFlat)
                        .tint(LapDuoTheme.emerald)
                }
            }
            .navigationTitle("折本 · 主机与调校")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showQRScanner) {
                QRScannerSheet { payload in
                    settings.upsertHost(payload)
                    selectedHostIndex = 0
                    dismiss()
                    session.connect(payload: payload, preferTailscale: false, fps: settings.streamFPS, quality: settings.streamQuality)
                }
            }
        }
    }
}
