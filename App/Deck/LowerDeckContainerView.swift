import LapDuoCore
import SwiftUI

/// Full Lower Foldable Display assembly:
/// - Top Row (hugging fold crease): AI Shortcut Macro Strip + Compact Console Rail + Chinese/Voice Direct-Inject Bar
/// - Main Body: Taptic Mechanical Trackpad / Split Trackpad+Keyboard / Full 68-Key Mechanical Keyboard
/// - Bottom Status Toast (strictly confined to Lower Deck so Upper Screen remains 100% unobstructed)
struct LowerDeckContainerView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?

    var onOpenWindowSwitcher: () -> Void
    var onOpenMacroEditor: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            LapDuoTheme.deckBg

            VStack(spacing: 7) {
                AIMacroStripView(
                    session: session,
                    settings: settings,
                    posture: posture,
                    hingeDegrees: hingeDegrees,
                    onOpenWindowSwitcher: onOpenWindowSwitcher,
                    onOpenMacroEditor: onOpenMacroEditor
                )

                deckWorkspace
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.top, 7)
            .padding(.horizontal, 9)
            .padding(.bottom, 8)

            if let toast = session.statusToast {
                Text(toast)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(LapDuoTheme.amber))
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var deckWorkspace: some View {
        switch session.deckLayout {
        case .trackpad:
            TapticTrackpadView(
                session: session,
                sensitivity: settings.trackpadSensitivity,
                compactMode: false
            )

        case .splitCombo:
            GeometryReader { geo in
                let isWide = geo.size.width >= 520
                if isWide {
                    HStack(spacing: 8) {
                        MechanicalKeyboardView(session: session, compactWidth: true)
                            .frame(width: floor(geo.size.width * 0.58))
                        TapticTrackpadView(
                            session: session,
                            sensitivity: settings.trackpadSensitivity,
                            compactMode: true
                        )
                    }
                } else {
                    VStack(spacing: 6) {
                        TapticTrackpadView(
                            session: session,
                            sensitivity: settings.trackpadSensitivity,
                            compactMode: true
                        )
                        .frame(height: max(105, floor(geo.size.height * 0.42)))

                        MechanicalKeyboardView(session: session, compactWidth: true)
                    }
                }
            }

        case .keyboard:
            MechanicalKeyboardView(session: session, compactWidth: false)
        }
    }
}
