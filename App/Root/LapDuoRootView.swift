import LapDuoCore
import SwiftUI

/// Unified Single-Stage Foldable Coordinator for iPhone Duo (`LapDuo 2.0`):
/// - Eliminates jarring hub -> session hard page cuts.
/// - Flat / Cover Launch: Photorealistic CNC Space-Black Studio Laptop (`ConnectionHubView`) with UI Notes warm porcelain
///   palette, 4 Xiaomi-Auto quick circles, draggable pure-white Half-Sheet, and seamless 1:1 zoom fly-in into the display.
/// - Half-Fold Launch (`~90°–135°`): Hardware-native `HalfFoldStandbyStageView` (upper screen is ALREADY the sleeping
///   computer display, lower screen is ALREADY the sleeping keyboard with glowing emerald Power key — wakes IN PLACE!).
/// - Active Session: 100% unobstructed `UpperScreenStageView` + pure neutral graphite `LowerDeckContainerView`.
struct LapDuoRootView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore

    @State private var hingeDegrees: Double?
    @State private var isClosedCover: Bool = false
    @State private var selectedHostIndex: Int = 0
    @State private var showHalfFoldSettingsSheet = false
    @State private var showWindowSwitcher = false
    @State private var showMacroEditor = false

    var body: some View {
        GeometryReader { geo in
            let layout = DuoPostureProbe.resolveGeometry(
                geo: geo,
                hingeDegrees: hingeDegrees,
                isClosed: isClosedCover,
                forceLaptopSplit: settings.forceLaptopSplit,
                preferLaptopSplitWhenFlat: settings.preferLaptopSplitWhenFlat
            )
            // Only enter Half-Fold Standby when the phone hinge is ACTUALLY physically bent (~65°–142°).
            // At 180° flat unfolded (or cover/nil hinge), ALWAYS launch into the photorealistic studio laptop (`ConnectionHubView`)!
            let physicallyHalfFolded: Bool = {
                guard let deg = hingeDegrees else { return false }
                return deg >= 65.0 && deg <= 142.0
            }()
            let isHalfFoldStandby = !session.state.isActive
                && physicallyHalfFolded
                && layout.lowerDeckRect != nil
            let useDarkStatusChrome = session.state.isActive || isHalfFoldStandby || isConnectingState

            ZStack(alignment: .topLeading) {
                (useDarkStatusChrome ? LapDuoTheme.canvasBg : LapDuoTheme.porcelainMid)
                    .ignoresSafeArea()

                if session.state.isActive {
                    activeFoldableSessionCanvas(layout: layout)
                        .transition(.opacity)
                } else if isHalfFoldStandby {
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
                                initialMode: mode
                            )
                        }
                    )
                    .transition(.opacity)
                } else {
                    ConnectionHubView(
                        session: session,
                        settings: settings,
                        posture: layout.posture,
                        hingeDegrees: hingeDegrees,
                        selectedHostIndex: $selectedHostIndex
                    )
                    .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.44, dampingFraction: 0.88), value: session.state.isActive)
            .preferredColorScheme(useDarkStatusChrome ? .dark : .light)
        }
        .ignoresSafeArea(.container, edges: session.state.isActive ? [.top, .bottom] : [])
        .statusBarHidden(session.state.isActive)
        .observeDuoHinge(degrees: $hingeDegrees, isClosed: $isClosedCover)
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

    @ViewBuilder
    private func activeFoldableSessionCanvas(layout: DuoLaptopGeometry) -> some View {
        if let lowerRect = layout.lowerDeckRect {
            // Split Foldable Posture (Half-Fold Laptop / Book Dual-Pane / Expanded Split)
            ZStack(alignment: .topLeading) {
                // 1. Upper (or Left) 100% unobstructed Remote Desktop / Terminal stage
                UpperScreenStageView(
                    session: session,
                    topCameraInset: layout.cameraSafeTopInset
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
                    onOpenWindowSwitcher: { showWindowSwitcher = true },
                    onOpenMacroEditor: { showMacroEditor = true }
                )
                .frame(width: lowerRect.width, height: lowerRect.height)
                .offset(x: lowerRect.minX, y: lowerRect.minY)
            }
        } else {
            // Outer Cover Display Compact Mode (when iPhone Duo is folded closed)
            GeometryReader { coverGeo in
                let topH = floor(coverGeo.size.height * 0.50)
                let bottomH = max(0, coverGeo.size.height - topH)
                VStack(spacing: 0) {
                    UpperScreenStageView(
                        session: session,
                        topCameraInset: layout.cameraSafeTopInset
                    )
                    .frame(width: coverGeo.size.width, height: topH)

                    LowerDeckContainerView(
                        session: session,
                        settings: settings,
                        posture: .coverCompact,
                        hingeDegrees: hingeDegrees,
                        onOpenWindowSwitcher: { showWindowSwitcher = true },
                        onOpenMacroEditor: { showMacroEditor = true }
                    )
                    .frame(width: coverGeo.size.width, height: bottomH)
                }
            }
        }
    }
}
