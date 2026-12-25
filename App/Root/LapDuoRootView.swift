import LapDuoCore
import SwiftUI

/// Root foldable stage coordinator for iPhone Duo:
/// - Observes live hardware hinge angle (`onHingeChange`) & crease division rect (`reservedRegions(kind: .division)`)
/// - In Half-Fold Laptop Mode / Split Mode: places `UpperScreenStageView` in `upperStageRect` (100% unobstructed!)
///   and `LowerDeckContainerView` in `lowerDeckRect`, separated by the physical crease gutter.
struct LapDuoRootView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore

    @State private var hingeDegrees: Double?
    @State private var isClosedCover: Bool = false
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

            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                if session.state.isActive {
                    activeFoldableSessionCanvas(layout: layout)
                } else {
                    ConnectionHubView(
                        session: session,
                        settings: settings,
                        posture: layout.posture,
                        hingeDegrees: hingeDegrees
                    )
                }
            }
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

                // 2. Physical Hinge Seam Anodized Divider Gutter
                if let seam = layout.hingeCreaseRect, seam.width > 0, seam.height > 0 {
                    ZStack {
                        Color(red: 0.03, green: 0.033, blue: 0.04)
                        if seam.width >= seam.height {
                            Capsule()
                                .fill(LapDuoTheme.amber.opacity(0.32))
                                .frame(width: 44, height: 2)
                        } else {
                            Capsule()
                                .fill(LapDuoTheme.amber.opacity(0.32))
                                .frame(width: 2, height: 44)
                        }
                    }
                    .frame(width: seam.width, height: seam.height)
                    .offset(x: seam.minX, y: seam.minY)
                }

                // 3. Lower (or Right) Taptic Mechanical Deck + Top AI Macro Strip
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
            // Outer Cover Display Compact Mode (when iPhone Duo is folded closed):
            // Top 56% unobstructed monitor glance + Bottom 44% one-thumb AI Macro & Mini Trackpad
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
