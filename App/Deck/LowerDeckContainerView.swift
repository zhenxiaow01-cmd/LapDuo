import LapDuoCore
import SwiftUI

/// Unibody Space-Black MacBook C-Deck Lower Display:
/// - Top `30pt`: Single-row OLED AI TouchBar
/// - Default `.laptopCDeck`: Upper `55%` recessed 5-row ANSI Laptop Keyboard + Lower `45%` centered MacBook Force-Touch Trackpad & Palmrests
/// - Optional `.trackpadOnly`: Full-area unibody glass trackpad when keyboard is collapsed
struct LowerDeckContainerView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?

    var onOpenWindowSwitcher: () -> Void
    var onOpenMacroEditor: () -> Void

    @State private var showDictationOverlay = false

    var body: some View {
        ZStack(alignment: .bottom) {
            // Pure neutral graphite unibody chassis (aligned with UI Notes Lingguang Dark #1A1A1C)
            LapDuoTheme.deckBg

            VStack(spacing: 5) {
                AIMacroStripView(
                    session: session,
                    settings: settings,
                    posture: posture,
                    hingeDegrees: hingeDegrees,
                    showDictationOverlay: $showDictationOverlay,
                    onOpenWindowSwitcher: onOpenWindowSwitcher,
                    onOpenMacroEditor: onOpenMacroEditor
                )

                GeometryReader { geo in
                    switch session.deckLayout {
                    case .laptopCDeck:
                        let spacing: CGFloat = 6
                        let kbHeight = floor((geo.size.height - spacing) * 0.55)
                        let padHeight = max(72, geo.size.height - spacing - kbHeight)

                        VStack(spacing: spacing) {
                            LaptopCDeckKeyboardView(
                                session: session,
                                showDictationOverlay: $showDictationOverlay
                            )
                            .frame(width: geo.size.width, height: kbHeight)

                            TapticTrackpadView(
                                session: session,
                                sensitivity: settings.trackpadSensitivity,
                                expandedFullDeck: false
                            )
                            .frame(width: geo.size.width, height: padHeight)
                        }

                    case .trackpadOnly:
                        TapticTrackpadView(
                            session: session,
                            sensitivity: settings.trackpadSensitivity,
                            expandedFullDeck: true
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }
            .padding(.top, 5)
            .padding(.horizontal, 7)
            .padding(.bottom, 6)

            if let toast = session.statusToast {
                Text(toast)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(LapDuoTheme.surfaceElevated)
                            .overlay(Capsule().strokeBorder(LapDuoTheme.emerald.opacity(0.5), lineWidth: 0.8))
                    )
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
    }
}
