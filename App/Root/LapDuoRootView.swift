import LapDuoCore
import QuartzCore
import SwiftUI

/// Outer-cover display ergonomic deck density for iPhone Duo when folded closed (`.coverCompact`):
/// - `.compactTrackpad`: ~75% large direct-touch desktop + sleek TouchBar & compact Force-Touch trackpad strip (default!)
/// - `.fullKeyboard`: ~48% direct-touch desktop + full 5-row C-Deck keyboard & trackpad when typing
/// (Use the TouchBar `⤢` button anytime to enter 100% full-screen desktop with keyboard/trackpad hidden!)
enum CoverCompactDeckMode: Int, CaseIterable {
    case compactTrackpad = 0
    case fullKeyboard = 1

    var next: CoverCompactDeckMode {
        self == .compactTrackpad ? .fullKeyboard : .compactTrackpad
    }

    var iconName: String {
        switch self {
        case .compactTrackpad: return "keyboard"
        case .fullKeyboard: return "keyboard.chevron.compact.down"
        }
    }
}

/// Unified Single-Stage Foldable Coordinator for iPhone Duo (`LapDuo 2.1`):
/// - Edge-to-edge full-bleed canvas eliminates the dead right-side black strip on iPhone Duo outer display.
/// - Choreographed 1:1 camera fly-in: real Space-Black laptop display glass zooms directly onto the live desktop
///   with ZERO black flash, and reverses smoothly back into the laptop when tapping `休眠`.
/// - Dedicated iPhone Duo Outer Cover Screen ergonomics (`.coverCompact`) + Half-Fold Hardware Standby (`65°–142°`).
struct LapDuoRootView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    @ObservedObject private var wxNotify = WeChatNotificationManager.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var hingeDegrees: Double?
    @State private var isClosedCover: Bool = false
    @State private var selectedHostIndex: Int = 0
    @State private var safeInsets: EdgeInsets = EdgeInsets()
    @State private var showHalfFoldSettingsSheet = false
    @State private var showWindowSwitcher = false
    @State private var showMacroEditor = false
    @State private var showQuickTransfer = false
    @State private var showPhraseDeck = false
    @State private var showWeChatInbox = false
    @State private var coverDeckMode: CoverCompactDeckMode = .compactTrackpad
    @State private var isFullScreenDesktop: Bool = false
    @State private var showFloatingMiniKeyboard: Bool = false
    @State private var autoFocusChineseSpotlight: Bool = false

    // Continuous Single-Stage Camera Fly-In Animation State
    @State private var flyInProgress: CGFloat = 0.0
    @State private var showHubOverlay: Bool = true
    @State private var flyInStartedAt: TimeInterval = 0
    @State private var transitionTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // 1. Live directional safe-area observer — explicitly ignores `.keyboard` so popping up iOS Chinese IME
            // NEVER mutates `safeInsets` or triggers a layout thrash / black flash on the remote video stage!
            GeometryReader { safeGeo in
                Color.clear
                    .onAppear { safeInsets = safeGeo.safeAreaInsets }
                    .onChange(of: safeGeo.safeAreaInsets) { _, newInsets in
                        safeInsets = newInsets
                    }
            }
            .ignoresSafeArea(.keyboard)
            .allowsHitTesting(false)

            // 2. Full-bleed edge-to-edge physical canvas (ZERO dead black right-side bars!)
            GeometryReader { geo in
                let layout = DuoPostureProbe.resolveGeometry(
                    geo: geo,
                    hingeDegrees: hingeDegrees,
                    isClosed: isClosedCover,
                    forceLaptopSplit: settings.forceLaptopSplit,
                    preferLaptopSplitWhenFlat: settings.preferLaptopSplitWhenFlat
                )
                // Only enter Half-Fold Standby when the phone hinge is ACTUALLY physically bent (`65°–142°`).
                let physicallyHalfFolded: Bool = {
                    guard let deg = hingeDegrees else { return false }
                    return deg >= 65.0 && deg <= 142.0
                }()
                let isHalfFoldStandby = !session.state.isActive
                    && physicallyHalfFolded
                    && layout.lowerDeckRect != nil
                let useDarkStatusChrome = session.state.isActive || isHalfFoldStandby || isConnectingState || flyInProgress > 0.35

                ZStack(alignment: .topLeading) {
                    (useDarkStatusChrome ? LapDuoTheme.canvasBg : LapDuoTheme.porcelainMid)
                        .ignoresSafeArea()

                    // Base Active Session Canvas (pre-rendered underneath during fly-in for 0ms seamless reveal!)
                    if session.state.isActive {
                        activeFoldableSessionCanvas(layout: layout, fullSize: geo.size)
                            .opacity(showHubOverlay ? Double(max(0.0, (flyInProgress - 0.55) / 0.45)) : 1.0)
                    }

                    // Foreground Launch / Standby Stage
                    if isHalfFoldStandby {
                        HalfFoldStandbyStageView(
                            session: session,
                            settings: settings,
                            layout: layout,
                            hingeDegrees: hingeDegrees,
                            selectedHostIndex: $selectedHostIndex,
                            onOpenHalfSheet: { showHalfFoldSettingsSheet = true },
                            onWakeHost: { host, mode in
                                session.connect(
                                    payload: host,
                                    preferTailscale: false,
                                    fps: settings.streamFPS,
                                    quality: settings.streamQuality,
                                    preset: settings.qualityPreset,
                                    initialMode: mode
                                )
                            }
                        )
                        .transition(.opacity)
                    } else if showHubOverlay || !session.state.isActive {
                        ConnectionHubView(
                            session: session,
                            settings: settings,
                            posture: layout.posture,
                            hingeDegrees: hingeDegrees,
                            safeInsets: safeInsets,
                            flyInProgress: flyInProgress,
                            selectedHostIndex: $selectedHostIndex,
                            onOpenWeChatInbox: { showWeChatInbox = true }
                        )
                        .opacity(session.state.isActive && !showHubOverlay ? 0.0 : 1.0)
                        .allowsHitTesting(!session.state.isActive)
                    }

                    // 3. Global WeChat-Only Live Notification Floating Banner (Works on BOTH Home Hub & Active Desktop!)
                    if let wxEvent = wxNotify.activeBanner {
                        wechatFloatingBanner(event: wxEvent, width: geo.size.width)
                            .padding(.top, max(12, safeInsets.top + 8))
                            .frame(width: geo.size.width, alignment: .top)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .zIndex(90)
                    }
                }
                .preferredColorScheme(useDarkStatusChrome ? .dark : .light)
            }
            .ignoresSafeArea()
        }
        .statusBarHidden(session.state.isActive)
        .observeDuoHinge(degrees: $hingeDegrees, isClosed: $isClosedCover)
        .onAppear {
            syncWeChatNotificationListener()
            wxNotify.onTapOpenWeChat = {
                jumpToPCWeChat()
            }
        }
        .onChange(of: settings.wechatNotificationsEnabled) { _, enabled in
            session.setWeChatNotificationsEnabled(enabled)
            syncWeChatNotificationListener()
            if enabled && wxNotify.authorizationStatus == .notDetermined {
                wxNotify.requestAuthorization()
            }
        }
        .onChange(of: selectedHostIndex) { _, _ in
            syncWeChatNotificationListener()
        }
        .onChange(of: session.state) { oldState, newState in
            handleSessionStateTransition(from: oldState, to: newState)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                session.handleAppBecameActive(autoSyncClipboard: settings.autoSyncClipboardOnForeground)
                syncWeChatNotificationListener()
            }
        }
        .onChange(of: settings.savedHosts.count) { _, newCount in
            if newCount == 0 {
                selectedHostIndex = 0
            } else if selectedHostIndex >= newCount {
                selectedHostIndex = max(0, newCount - 1)
            }
            syncWeChatNotificationListener()
        }
        .sheet(isPresented: $showWindowSwitcher) {
            WindowSwitcherSheet(session: session, settings: settings)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showMacroEditor) {
            AIMacroEditorSheet(settings: settings)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showQuickTransfer) {
            QuickTransferSheet(session: session, settings: settings)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showPhraseDeck) {
            PhraseDeckSheet(session: session, settings: settings)
                .presentationDetents([.medium, .large])
        }
        .onReceive(NotificationCenter.default.publisher(for: .lapDuoOpenWeChatDeepLink)) { _ in
            jumpToPCWeChat()
        }
        .sheet(isPresented: $showWeChatInbox) {
            let currentHost = settings.savedHosts.indices.contains(selectedHostIndex)
                ? settings.savedHosts[selectedHostIndex]
                : settings.savedHosts.first
            WeChatInboxSheet(
                session: session,
                manager: wxNotify,
                settings: settings,
                activeHost: currentHost,
                onJumpToWeChat: { jumpToPCWeChat() }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showHalfFoldSettingsSheet) {
            HalfFoldControlModalSheet(
                session: session,
                settings: settings,
                selectedHostIndex: $selectedHostIndex
            )
            .presentationDetents([.medium, .large])
        }
    }

    private var isConnectingState: Bool {
        if case .connecting = session.state { return true }
        return false
    }

    // MARK: - Continuous 1:1 Enter / Exit Camera Fly-In Choreography

    private func handleSessionStateTransition(from oldState: SessionConnectionState, to newState: SessionConnectionState) {
        transitionTask?.cancel()
        transitionTask = nil

        switch newState {
        case .connecting:
            showHubOverlay = true
            flyInStartedAt = CACurrentMediaTime()
            withAnimation(.spring(response: 0.56, dampingFraction: 0.88)) {
                flyInProgress = 1.0
            }

        case .connected:
            let elapsed = CACurrentMediaTime() - flyInStartedAt
            if flyInProgress < 0.5 {
                // Instant connect (e.g. Sandbox or ultra-fast LAN): still play full silky fly-in!
                showHubOverlay = true
                flyInStartedAt = CACurrentMediaTime()
                withAnimation(.spring(response: 0.52, dampingFraction: 0.88)) {
                    flyInProgress = 1.0
                }
            }
            let minFlyInDuration = 0.46
            let remaining = max(0.08, minFlyInDuration - elapsed)
            transitionTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled, session.state.isActive else { return }
                withAnimation(.easeOut(duration: 0.24)) {
                    showHubOverlay = false
                }
            }

        case .idle:
            isFullScreenDesktop = false
            showFloatingMiniKeyboard = false
            autoFocusChineseSpotlight = false
            if oldState.isActive {
                // Reverse fly-out: desktop zooms smoothly back into the real Space-Black laptop bezel!
                flyInProgress = 1.0
                showHubOverlay = true
                transitionTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 25_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(response: 0.50, dampingFraction: 0.86)) {
                        flyInProgress = 0.0
                    }
                }
            } else {
                showHubOverlay = true
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    flyInProgress = 0.0
                }
            }

        case .failed:
            showHubOverlay = true
            withAnimation(.spring(response: 0.46, dampingFraction: 0.85)) {
                flyInProgress = 0.0
            }
        }
    }

    // MARK: - Active Session Canvas (SINGLE Persistent Video Stage — ZERO WKWebView teardown/blackout on full-screen or keyboard!)

    @ViewBuilder
    private func activeFoldableSessionCanvas(layout: DuoLaptopGeometry, fullSize: CGSize) -> some View {
        let bottomPad = max(8, safeInsets.bottom)
        let coverDeckHeight: CGFloat = {
            switch coverDeckMode {
            case .compactTrackpad:
                return min(154, max(118, floor(fullSize.height * 0.24))) + bottomPad * 0.5
            case .fullKeyboard:
                return min(340, max(250, floor(fullSize.height * 0.52)))
            }
        }()

        // Compute the unified persistent stage rectangle across ALL 3 modes so `UpperScreenStageView`
        // (and its live TailRemote WebRTC `WKWebView`) is NEVER destroyed or reloaded!
        let stageRect: CGRect = {
            if isFullScreenDesktop {
                return CGRect(origin: .zero, size: fullSize)
            }
            if layout.lowerDeckRect != nil {
                return layout.upperStageRect
            }
            let topH = max(180, fullSize.height - coverDeckHeight)
            return CGRect(x: 0, y: 0, width: fullSize.width, height: topH)
        }()

        ZStack(alignment: .topLeading) {
            // 1. SINGLE Persistent 100% Unobstructed Direct-Touch Remote Desktop / Terminal Stage
            UpperScreenStageView(
                session: session,
                topCameraInset: max(layout.cameraSafeTopInset, safeInsets.top)
            )
            .id("persistent-upper-stage")
            .frame(width: stageRect.width, height: stageRect.height)
            .offset(x: stageRect.minX, y: stageRect.minY)
            .ignoresSafeArea(.keyboard)

            // 2. Non-Full-Screen Hinge Seam + Lower Deck (Split Mode or Outer Cover Mode)
            if !isFullScreenDesktop {
                if let lowerRect = layout.lowerDeckRect {
                    if let seam = layout.hingeCreaseRect, seam.width > 0, seam.height > 0 {
                        ZStack {
                            Color(red: 0.050, green: 0.051, blue: 0.055)
                            if seam.width >= seam.height {
                                Capsule()
                                    .fill(Color.white.opacity(0.24))
                                    .frame(width: 48, height: 2)
                            } else {
                                Capsule()
                                    .fill(Color.white.opacity(0.24))
                                    .frame(width: 2, height: 48)
                            }
                        }
                        .frame(width: seam.width, height: seam.height)
                        .offset(x: seam.minX, y: seam.minY)
                    }

                    LowerDeckContainerView(
                        session: session,
                        settings: settings,
                        posture: layout.posture,
                        hingeDegrees: hingeDegrees,
                        bottomSafeInset: safeInsets.bottom,
                        coverDeckMode: $coverDeckMode,
                        isFullScreenDesktop: $isFullScreenDesktop,
                        showFloatingMiniKeyboard: $showFloatingMiniKeyboard,
                        onRequestChineseSpotlight: {
                            autoFocusChineseSpotlight = true
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                showFloatingMiniKeyboard = true
                            }
                        },
                        onOpenWindowSwitcher: { showWindowSwitcher = true },
                        onOpenMacroEditor: { showMacroEditor = true },
                        onOpenQuickTransfer: { showQuickTransfer = true },
                        onOpenPhraseDeck: { showPhraseDeck = true },
                        onOpenWeChatInbox: { showWeChatInbox = true }
                    )
                    .frame(width: lowerRect.width, height: lowerRect.height)
                    .offset(x: lowerRect.minX, y: lowerRect.minY)
                    .offset(y: showHubOverlay ? 36 : 0)
                    .animation(.spring(response: 0.44, dampingFraction: 0.86), value: showHubOverlay)
                } else {
                    LowerDeckContainerView(
                        session: session,
                        settings: settings,
                        posture: .coverCompact,
                        hingeDegrees: hingeDegrees,
                        bottomSafeInset: safeInsets.bottom,
                        coverDeckMode: $coverDeckMode,
                        isFullScreenDesktop: $isFullScreenDesktop,
                        showFloatingMiniKeyboard: $showFloatingMiniKeyboard,
                        onRequestChineseSpotlight: {
                            autoFocusChineseSpotlight = true
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                showFloatingMiniKeyboard = true
                            }
                        },
                        onOpenWindowSwitcher: { showWindowSwitcher = true },
                        onOpenMacroEditor: { showMacroEditor = true },
                        onOpenQuickTransfer: { showQuickTransfer = true },
                        onOpenPhraseDeck: { showPhraseDeck = true },
                        onOpenWeChatInbox: { showWeChatInbox = true }
                    )
                    .frame(width: fullSize.width, height: coverDeckHeight)
                    .offset(x: 0, y: stageRect.height)
                }
            }

            // 2.5 Non-Intrusive Seamless Network Handoff Pill (keeps last live frame visible with ZERO blackout!)
            if let banner = session.seamlessReconnectBanner {
                VStack {
                    HStack(spacing: 7) {
                        ProgressView()
                            .scaleEffect(0.72)
                            .tint(LapDuoTheme.emerald)
                        Text(banner)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.86))
                            .overlay(Capsule().strokeBorder(LapDuoTheme.emerald.opacity(0.45), lineWidth: 0.8))
                    )
                    .padding(.top, max(10, safeInsets.top + 6))
                    Spacer()
                }
                .frame(width: fullSize.width, height: fullSize.height)
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 3. Full-Screen Bottom Minimal Control Pill
            if isFullScreenDesktop {
                VStack {
                    Spacer()
                    HStack(spacing: 7) {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                                showFloatingMiniKeyboard.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showFloatingMiniKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(showFloatingMiniKeyboard ? "收起" : "小键盘")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(showFloatingMiniKeyboard ? Color.black : LapDuoTheme.emerald)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(
                                Capsule().fill(showFloatingMiniKeyboard ? LapDuoTheme.emerald : LapDuoTheme.emerald.opacity(0.18))
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            session.toggleAudio()
                        } label: {
                            Image(systemName: session.isAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(session.isAudioEnabled ? Color.black : Color.white.opacity(0.88))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(session.isAudioEnabled ? LapDuoTheme.emerald : Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            session.isLoupePrecisionMode.toggle()
                            if !session.isLoupePrecisionMode {
                                session.videoStage.loupeActive = false
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(session.isLoupePrecisionMode ? Color.black : Color.white.opacity(0.88))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(session.isLoupePrecisionMode ? LapDuoTheme.emerald : Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: false)
                            showQuickTransfer = true
                        } label: {
                            Image(systemName: "arrow.up.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.88))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            session.captureHDScreenshotToPhotos()
                        } label: {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(session.isCapturingScreenshot ? LapDuoTheme.emerald : Color.white.opacity(0.88))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: false)
                            showPhraseDeck = true
                        } label: {
                            Image(systemName: "bolt.horizontal.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(LapDuoTheme.amber)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: false)
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                                showFloatingMiniKeyboard = false
                                isFullScreenDesktop = false
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "rectangle.split.1x2")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("分屏")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        if session.zoomScale > 1.02 {
                            Button {
                                TapticEngineManager.shared.mechKeyPress(isModifier: false)
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                    session.zoomScale = 1.0
                                }
                            } label: {
                                Text("1.0x")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(LapDuoTheme.emerald)
                                    .padding(.horizontal, 8)
                                    .frame(height: 26)
                                    .background(Capsule().fill(LapDuoTheme.emerald.opacity(0.18)))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            TapticEngineManager.shared.trackpadPressDown()
                            session.disconnect()
                        } label: {
                            Image(systemName: "power")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color(red: 0.08, green: 0.085, blue: 0.095).opacity(0.78))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7))
                    )
                    .padding(.bottom, max(10, safeInsets.bottom + 4))
                }
                .frame(width: fullSize.width, height: fullSize.height)
            }

            // 3.5 Saved HD Screenshot Floating Preview + One-Tap System Share Pill
            if let savedImg = session.lastSavedScreenshotImage {
                VStack {
                    Spacer()
                    HStack {
                        HStack(spacing: 8) {
                            Image(uiImage: savedImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 44, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("已存相册")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(LapDuoTheme.emerald)
                                ShareLink(
                                    item: Image(uiImage: savedImg),
                                    preview: SharePreview("LapDuo 电脑原画截屏", image: Image(uiImage: savedImg))
                                ) {
                                    Text("立即转发 ›")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                }
                            }

                            Button {
                                session.dismissSavedScreenshotPreview()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(Color.white.opacity(0.65))
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.92))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(LapDuoTheme.emerald.opacity(0.55), lineWidth: 0.9)
                                )
                        )
                        .shadow(color: Color.black.opacity(0.45), radius: 12, x: 0, y: 6)
                        Spacer()
                    }
                    .padding(.leading, max(12, safeInsets.leading + 8))
                    .padding(.bottom, isFullScreenDesktop ? max(56, safeInsets.bottom + 50) : max(18, safeInsets.bottom + 12))
                }
                .frame(width: fullSize.width, height: fullSize.height)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // 4. Floating Mini Virtual Keyboard (works cleanly in Full-Screen, Outer Cover, AND Split Chinese Spotlight!)
            if showFloatingMiniKeyboard {
                FloatingMiniKeyboardOverlay(
                    session: session,
                    isPresented: $showFloatingMiniKeyboard,
                    autoFocusChinese: $autoFocusChineseSpotlight,
                    containerSize: fullSize,
                    safeInsets: safeInsets,
                    bottomClearance: isFullScreenDesktop ? max(54, safeInsets.bottom + 48) : max(14, safeInsets.bottom + 8)
                )
                .frame(width: fullSize.width, height: fullSize.height)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isFullScreenDesktop)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: coverDeckMode)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: showFloatingMiniKeyboard)
    }

    // MARK: - V3.1 WeChat-Only Live Banner & Direct Jump Helper

    private func syncWeChatNotificationListener() {
        session.wechatNotificationsEnabled = settings.wechatNotificationsEnabled
        let host = settings.savedHosts.indices.contains(selectedHostIndex)
            ? settings.savedHosts[selectedHostIndex]
            : settings.savedHosts.first
        wxNotify.updateListener(deviceID: host?.deviceCode, enabled: settings.wechatNotificationsEnabled)
    }

    private func jumpToPCWeChat() {
        wxNotify.dismissBanner()
        wxNotify.markAllRead()
        let wechatShortcut = QuickAppShortcut(id: "app-wechat", title: "微信", sfSymbol: "message.fill", query: "wechat", accentHex: "22C55E")
        if session.state.isActive {
            session.focusQuickApp(wechatShortcut)
            return
        }
        guard let host = (settings.savedHosts.indices.contains(selectedHostIndex)
            ? settings.savedHosts[selectedHostIndex]
            : settings.savedHosts.first) else { return }
        session.connect(
            payload: host,
            preferTailscale: false,
            fps: settings.streamFPS,
            quality: settings.streamQuality,
            preset: settings.qualityPreset,
            initialMode: .desktop,
            onConnectedAction: {
                session.focusQuickApp(wechatShortcut)
            }
        )
    }

    private func wechatFloatingBanner(event: WeChatNotificationEvent, width: CGFloat) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(LapDuoTheme.emerald.opacity(0.22))
                    .frame(width: 30, height: 30)
                Image(systemName: "message.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LapDuoTheme.emerald)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("微信 · \(event.sender)")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(event.preview)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                TapticEngineManager.shared.mechKeyPress(isModifier: true)
                jumpToPCWeChat()
            } label: {
                Text("切到微信")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(LapDuoTheme.emerald))
            }
            .buttonStyle(.plain)

            Button {
                wxNotify.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: min(420, max(260, width - 24)))
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.08, green: 0.10, blue: 0.11).opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(LapDuoTheme.emerald.opacity(0.60), lineWidth: 1)
                )
        )
        .shadow(color: Color.black.opacity(0.42), radius: 16, x: 0, y: 8)
    }
}
