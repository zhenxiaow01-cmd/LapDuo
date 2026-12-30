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

    @State private var hingeDegrees: Double?
    @State private var isClosedCover: Bool = false
    @State private var selectedHostIndex: Int = 0
    @State private var safeInsets: EdgeInsets = EdgeInsets()
    @State private var showHalfFoldSettingsSheet = false
    @State private var showWindowSwitcher = false
    @State private var showMacroEditor = false
    @State private var coverDeckMode: CoverCompactDeckMode = .compactTrackpad
    @State private var isFullScreenDesktop: Bool = false
    @State private var showFloatingMiniKeyboard: Bool = false
    @State private var miniKeyboardDockedAtTop: Bool = false

    // Continuous Single-Stage Camera Fly-In Animation State
    @State private var flyInProgress: CGFloat = 0.0
    @State private var showHubOverlay: Bool = true
    @State private var flyInStartedAt: TimeInterval = 0
    @State private var transitionTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // 1. Live directional safe-area observer (reads Duo's asymmetric outer/inner camera & vertical bar insets)
            GeometryReader { safeGeo in
                Color.clear
                    .onAppear { safeInsets = safeGeo.safeAreaInsets }
                    .onChange(of: safeGeo.safeAreaInsets) { _, newInsets in
                        safeInsets = newInsets
                    }
            }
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
                            selectedHostIndex: $selectedHostIndex
                        )
                        .opacity(session.state.isActive && !showHubOverlay ? 0.0 : 1.0)
                        .allowsHitTesting(!session.state.isActive)
                    }
                }
                .preferredColorScheme(useDarkStatusChrome ? .dark : .light)
            }
            .ignoresSafeArea()
        }
        .statusBarHidden(session.state.isActive)
        .observeDuoHinge(degrees: $hingeDegrees, isClosed: $isClosedCover)
        .onChange(of: session.state) { oldState, newState in
            handleSessionStateTransition(from: oldState, to: newState)
        }
        .onChange(of: settings.savedHosts.count) { _, newCount in
            if newCount == 0 {
                selectedHostIndex = 0
            } else if selectedHostIndex >= newCount {
                selectedHostIndex = max(0, newCount - 1)
            }
        }
        .sheet(isPresented: $showWindowSwitcher) {
            WindowSwitcherSheet(session: session, settings: settings)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showMacroEditor) {
            AIMacroEditorSheet(settings: settings)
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

    // MARK: - Active Session Canvas (Split Laptop Posture & Dedicated Outer Cover Screen Posture)

    @ViewBuilder
    private func activeFoldableSessionCanvas(layout: DuoLaptopGeometry, fullSize: CGSize) -> some View {
        if isFullScreenDesktop {
            // 100% True Full-Screen Direct-Touch Desktop (Keyboard & Trackpad completely hidden!)
            // Floating Mini Virtual Keyboard pops up OVER the desktop with ZERO screen resizing!
            ZStack(alignment: miniKeyboardDockedAtTop ? .top : .bottom) {
                UpperScreenStageView(
                    session: session,
                    topCameraInset: max(layout.cameraSafeTopInset, safeInsets.top)
                )
                .frame(width: fullSize.width, height: fullSize.height)

                if showFloatingMiniKeyboard {
                    FloatingMiniKeyboardOverlay(
                        session: session,
                        isPresented: $showFloatingMiniKeyboard,
                        dockedAtTop: $miniKeyboardDockedAtTop
                    )
                    .padding(.top, miniKeyboardDockedAtTop ? max(16, safeInsets.top + 8) : 0)
                    .padding(.bottom, miniKeyboardDockedAtTop ? 0 : max(52, safeInsets.bottom + 46))
                    .transition(.move(edge: miniKeyboardDockedAtTop ? .top : .bottom).combined(with: .opacity))
                }

                // Slim unobtrusive bottom pill tucked cleanly above the home indicator
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            TapticEngineManager.shared.mechKeyPress(isModifier: true)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                                showFloatingMiniKeyboard.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showFloatingMiniKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(showFloatingMiniKeyboard ? "收起键盘" : "小键盘")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(showFloatingMiniKeyboard ? Color.black : LapDuoTheme.emerald)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(
                                Capsule().fill(showFloatingMiniKeyboard ? LapDuoTheme.emerald : LapDuoTheme.emerald.opacity(0.18))
                            )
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
            }
            .transition(.opacity)
        } else if let lowerRect = layout.lowerDeckRect {
            // Split Foldable Posture (Half-Fold Laptop / Book Dual-Pane / Expanded Unfolded Split)
            ZStack(alignment: .topLeading) {
                // 1. Upper (or Left) 100% unobstructed Direct-Touch Remote Desktop / Terminal stage
                UpperScreenStageView(
                    session: session,
                    topCameraInset: max(layout.cameraSafeTopInset, safeInsets.top)
                )
                .frame(width: layout.upperStageRect.width, height: layout.upperStageRect.height)
                .offset(x: layout.upperStageRect.minX, y: layout.upperStageRect.minY)

                // 2. Physical Hinge Seam Pure Neutral Graphite Divider Gutter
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

                // 3. Lower (or Right) Neutral Graphite Mechanical Deck + OLED TouchBar
                LowerDeckContainerView(
                    session: session,
                    settings: settings,
                    posture: layout.posture,
                    hingeDegrees: hingeDegrees,
                    bottomSafeInset: safeInsets.bottom,
                    coverDeckMode: $coverDeckMode,
                    isFullScreenDesktop: $isFullScreenDesktop,
                    showFloatingMiniKeyboard: $showFloatingMiniKeyboard,
                    onOpenWindowSwitcher: { showWindowSwitcher = true },
                    onOpenMacroEditor: { showMacroEditor = true }
                )
                .frame(width: lowerRect.width, height: lowerRect.height)
                .offset(x: lowerRect.minX, y: lowerRect.minY)
                .offset(y: showHubOverlay ? 36 : 0)
                .animation(.spring(response: 0.44, dampingFraction: 0.86), value: showHubOverlay)
            }
        } else {
            // Dedicated iPhone Duo Outer Cover Display Mode (`.coverCompact`):
            // Full edge-to-edge width + large Direct-Touch Desktop + Floating Mini Virtual Keyboard (ZERO screen shrinking!)
            let bottomPad = max(8, safeInsets.bottom)
            let deckHeight: CGFloat = {
                switch coverDeckMode {
                case .compactTrackpad:
                    return min(154, max(118, floor(fullSize.height * 0.24))) + bottomPad * 0.5
                case .fullKeyboard:
                    return min(340, max(250, floor(fullSize.height * 0.52)))
                }
            }()
            let topH = max(180, fullSize.height - deckHeight)

            ZStack(alignment: miniKeyboardDockedAtTop ? .top : .bottom) {
                VStack(spacing: 0) {
                    UpperScreenStageView(
                        session: session,
                        topCameraInset: max(layout.cameraSafeTopInset, safeInsets.top)
                    )
                    .frame(width: fullSize.width, height: topH)

                    LowerDeckContainerView(
                        session: session,
                        settings: settings,
                        posture: .coverCompact,
                        hingeDegrees: hingeDegrees,
                        bottomSafeInset: safeInsets.bottom,
                        coverDeckMode: $coverDeckMode,
                        isFullScreenDesktop: $isFullScreenDesktop,
                        showFloatingMiniKeyboard: $showFloatingMiniKeyboard,
                        onOpenWindowSwitcher: { showWindowSwitcher = true },
                        onOpenMacroEditor: { showMacroEditor = true }
                    )
                    .frame(width: fullSize.width, height: deckHeight)
                }

                if showFloatingMiniKeyboard {
                    FloatingMiniKeyboardOverlay(
                        session: session,
                        isPresented: $showFloatingMiniKeyboard,
                        dockedAtTop: $miniKeyboardDockedAtTop
                    )
                    .padding(.top, miniKeyboardDockedAtTop ? max(16, safeInsets.top + 8) : 0)
                    .padding(.bottom, miniKeyboardDockedAtTop ? 0 : max(14, safeInsets.bottom + 8))
                    .transition(.move(edge: miniKeyboardDockedAtTop ? .top : .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.86), value: coverDeckMode)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: showFloatingMiniKeyboard)
        }
    }
}
