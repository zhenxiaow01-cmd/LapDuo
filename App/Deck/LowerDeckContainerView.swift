import LapDuoCore
import SwiftUI

/// Unibody Space-Black MacBook C-Deck Lower Display:
/// - Top `30pt`: Single-row OLED AI TouchBar
/// - On unfolded/half-folded iPhone Duo:
///   * Default `.laptopCDeck`: Upper `55%` recessed 5-row ANSI Laptop Keyboard + Lower `45%` centered Force-Touch Trackpad
///   * Optional `.trackpadOnly`: Full-area unibody glass trackpad when keyboard is collapsed
/// - On iPhone Duo Outer Cover Display (`.coverCompact`):
///   * `.compactTrackpad`: Sleek TouchBar + wide compact Force-Touch trackpad (leaves ~75% screen for Direct-Touch Desktop!)
///   * `.fullKeyboard`: Expands full 5-row keyboard + compact trackpad on demand
///   * Tap TouchBar `⤢` anytime to enter 100% full-screen desktop with keyboard & trackpad completely hidden!
struct LowerDeckContainerView: View {
    @ObservedObject var session: RemoteSessionClient
    @ObservedObject var settings: LapDuoSettingsStore
    let posture: DuoLaptopPosture
    let hingeDegrees: Double?
    var bottomSafeInset: CGFloat = 0
    @Binding var coverDeckMode: CoverCompactDeckMode
    @Binding var isFullScreenDesktop: Bool
    @Binding var showFloatingMiniKeyboard: Bool

    var onRequestChineseSpotlight: () -> Void
    var onOpenWindowSwitcher: () -> Void
    var onOpenMacroEditor: () -> Void
    var onOpenQuickTransfer: () -> Void
    var onOpenPhraseDeck: () -> Void
    var onOpenWeChatInbox: () -> Void

    @State private var showDictationOverlay = false

    private var isCoverCompact: Bool {
        posture == .coverCompact
    }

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
                    coverDeckMode: $coverDeckMode,
                    isFullScreenDesktop: $isFullScreenDesktop,
                    showFloatingMiniKeyboard: $showFloatingMiniKeyboard,
                    showDictationOverlay: $showDictationOverlay,
                    onRequestChineseSpotlight: onRequestChineseSpotlight,
                    onOpenWindowSwitcher: onOpenWindowSwitcher,
                    onOpenMacroEditor: onOpenMacroEditor,
                    onOpenQuickTransfer: onOpenQuickTransfer,
                    onOpenPhraseDeck: onOpenPhraseDeck,
                    onOpenWeChatInbox: onOpenWeChatInbox
                )

                if isCoverCompact {
                    coverCompactDeckBody
                } else {
                    unfoldedDeckBody
                }
            }
            .padding(.top, 5)
            .padding(.horizontal, 7)
            .padding(.bottom, max(6, bottomSafeInset * 0.55))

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
                    .padding(.bottom, max(10, bottomSafeInset * 0.65))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var coverCompactDeckBody: some View {
        switch coverDeckMode {
        case .compactTrackpad:
            TapticTrackpadView(
                session: session,
                sensitivity: settings.trackpadSensitivity,
                expandedFullDeck: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .fullKeyboard:
            GeometryReader { geo in
                let spacing: CGFloat = 5
                let kbHeight = floor((geo.size.height - spacing) * 0.66)
                let padHeight = max(56, geo.size.height - spacing - kbHeight)

                VStack(spacing: spacing) {
                    LaptopCDeckKeyboardView(
                        session: session,
                        showDictationOverlay: $showDictationOverlay
                    )
                    .frame(width: geo.size.width, height: kbHeight)

                    TapticTrackpadView(
                        session: session,
                        sensitivity: settings.trackpadSensitivity,
                        expandedFullDeck: true
                    )
                    .frame(width: geo.size.width, height: padHeight)
                }
            }
        }
    }

    private var unfoldedDeckBody: some View {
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
}
