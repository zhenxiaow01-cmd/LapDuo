import LapDuoCore
import SwiftUI
import UIKit

/// Native UIKit multi-touch MacBook Force-Touch surface:
/// - 1-finger move -> velocity-accelerated cursor motion (`TrackpadKinematics`)
/// - 1-finger tap  -> Left click (or bottom-right corner tap -> Secondary Right click, just like MacBook!)
/// - 2-finger tap  -> Right click + dual-detent Taptic snap
/// - 2-finger drag (or invisible right-edge 22pt single-finger slide) -> Smooth scroll + ratchet wheel Taptic ticks
struct MultiTouchTrackpadRepresentable: UIViewRepresentable {
    var sensitivity: Double
    var onMoveDelta: (Double, Double) -> Void
    var onLeftClick: () -> Void
    var onRightClick: () -> Void
    var onScrollDelta: (Double, Double) -> Void
    var onEdgeScrollActiveChanged: (Bool) -> Void

    func makeUIView(context: Context) -> TrackpadTouchUIView {
        let view = TrackpadTouchUIView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        updateCallbacks(on: view)
        return view
    }

    func updateUIView(_ uiView: TrackpadTouchUIView, context: Context) {
        uiView.kinematics.sensitivity = sensitivity
        updateCallbacks(on: uiView)
    }

    private func updateCallbacks(on view: TrackpadTouchUIView) {
        view.onMoveDelta = onMoveDelta
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        view.onScrollDelta = onScrollDelta
        view.onEdgeScrollActiveChanged = onEdgeScrollActiveChanged
    }
}

final class TrackpadTouchUIView: UIView {
    var kinematics = TrackpadKinematics(sensitivity: 1.15, scrollStepPoints: 14.0, leftEdgeSystemGuardPoints: 16.0)
    var ratchet = ScrollRatchetAccumulator(stepPoints: 13.5)

    var onMoveDelta: ((Double, Double) -> Void)?
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onScrollDelta: ((Double, Double) -> Void)?
    var onEdgeScrollActiveChanged: ((Bool) -> Void)?

    private var activeTouches: Set<UITouch> = []
    private var maxSimultaneousTouches: Int = 0
    private var touchBeganTimestamp: TimeInterval = 0
    private var startPoint: CGPoint = .zero
    private var totalMovementPoints: CGFloat = 0
    private var lastCentroid: CGPoint = .zero
    private var lastMoveTimestamp: TimeInterval = 0
    private var isBlockedByLeftEdgeGuard = false
    private var isRightEdgeSingleFingerScroll = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouches.isEmpty, let first = touches.first {
            let loc = first.location(in: self)
            startPoint = loc
            isBlockedByLeftEdgeGuard = kinematics.isInsideLeftEdgeGuard(startX: loc.x)
            isRightEdgeSingleFingerScroll = (bounds.width > 80) && (loc.x >= bounds.width - 22)
            if isRightEdgeSingleFingerScroll {
                onEdgeScrollActiveChanged?(true)
            }
            touchBeganTimestamp = first.timestamp
            lastMoveTimestamp = first.timestamp
            totalMovementPoints = 0
            maxSimultaneousTouches = 0
            ratchet.reset()
        }
        activeTouches.formUnion(touches)
        maxSimultaneousTouches = max(maxSimultaneousTouches, activeTouches.count)
        if maxSimultaneousTouches >= 2 && isRightEdgeSingleFingerScroll {
            isRightEdgeSingleFingerScroll = false
            onEdgeScrollActiveChanged?(false)
        }
        lastCentroid = computeCentroid()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !activeTouches.isEmpty else { return }
        if activeTouches.count == 1 && isBlockedByLeftEdgeGuard {
            return
        }

        let now = touches.first?.timestamp ?? CACurrentMediaTime()
        let dt = max(0.004, now - lastMoveTimestamp)
        lastMoveTimestamp = now

        let current = computeCentroid()
        let rawDX = current.x - lastCentroid.x
        let rawDY = current.y - lastCentroid.y
        lastCentroid = current
        totalMovementPoints += hypot(rawDX, rawDY)

        if activeTouches.count >= 2 || isRightEdgeSingleFingerScroll {
            let ticks = ratchet.consume(dx: rawDX, dy: rawDY)
            if ticks.ticksX != 0 || ticks.ticksY != 0 {
                Task { @MainActor in
                    TapticEngineManager.shared.scrollWheelTick()
                }
            }
            let xDelta = isRightEdgeSingleFingerScroll ? 0.0 : Double(rawDX) * 2.2
            onScrollDelta?(xDelta, Double(rawDY) * 2.5)
        } else {
            let vec = kinematics.acceleratedDelta(rawDX: rawDX, rawDY: rawDY, dtSeconds: dt)
            onMoveDelta?(Double(vec.dx), Double(vec.dy))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let endTime = touches.first?.timestamp ?? CACurrentMediaTime()
        activeTouches.subtract(touches)

        if activeTouches.isEmpty {
            if isRightEdgeSingleFingerScroll {
                isRightEdgeSingleFingerScroll = false
                onEdgeScrollActiveChanged?(false)
            }
            let elapsed = endTime - touchBeganTimestamp
            if !isBlockedByLeftEdgeGuard && elapsed < 0.25 && totalMovementPoints < 11.0 {
                // MacBook secondary-click corner: bottom-right 22% width x 28% height
                let inBottomRightCorner = (startPoint.x >= bounds.width * 0.78) && (startPoint.y >= bounds.height * 0.72)
                if maxSimultaneousTouches >= 2 || inBottomRightCorner {
                    Task { @MainActor in
                        TapticEngineManager.shared.rightClickDetent()
                    }
                    onRightClick?()
                } else if maxSimultaneousTouches == 1 {
                    Task { @MainActor in
                        TapticEngineManager.shared.trackpadPressDown()
                    }
                    onLeftClick?()
                }
            }
            maxSimultaneousTouches = 0
            isBlockedByLeftEdgeGuard = false
        } else {
            lastCentroid = computeCentroid()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.removeAll()
        maxSimultaneousTouches = 0
        isBlockedByLeftEdgeGuard = false
        if isRightEdgeSingleFingerScroll {
            isRightEdgeSingleFingerScroll = false
            onEdgeScrollActiveChanged?(false)
        }
    }

    private func computeCentroid() -> CGPoint {
        guard !activeTouches.isEmpty else { return .zero }
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for t in activeTouches {
            let p = t.location(in: self)
            sumX += p.x
            sumY += p.y
        }
        let n = CGFloat(activeTouches.count)
        return CGPoint(x: sumX / n, y: sumY / n)
    }
}

/// MacBook Pro Unibody Force-Touch Trackpad + Brushed Palmrest Flanks:
/// - Zero cluttered text watermarks, zero bulky button bars, zero thick orange scroll boxes.
/// - Centered `76%` glass trackpad in Laptop C-Deck mode (or `94%` in Trackpad-Only mode), flanked by palm-rejection rests.
/// - Subtle flush Drag-Lock sensor tucked cleanly into the left palmrest.
struct TapticTrackpadView: View {
    @ObservedObject var session: RemoteSessionClient
    let sensitivity: Double
    var expandedFullDeck: Bool = false

    @State private var isEdgeScrolling = false

    var body: some View {
        GeometryReader { geo in
            let padWidthRatio: CGFloat = expandedFullDeck ? 0.94 : 0.76
            let padW = floor(geo.size.width * padWidthRatio)
            let sideMarginW = max(18, floor((geo.size.width - padW) * 0.5))

            HStack(spacing: 0) {
                // Left MacBook Palmrest (with flush minimal Drag-Lock dot)
                ZStack {
                    Color.clear
                    Button {
                        session.toggleDragLock()
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: session.isDragLocked ? "lock.fill" : "hand.draw")
                                .font(.system(size: 11, weight: .semibold))
                            if sideMarginW >= 44 {
                                Text(session.isDragLocked ? "锁定" : "拖拽")
                                    .font(.system(size: 9, weight: .medium))
                            }
                        }
                        .foregroundStyle(session.isDragLocked ? Color.black : LapDuoTheme.textMuted)
                        .frame(width: min(42, sideMarginW - 6), height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(session.isDragLocked ? LapDuoTheme.amber : Color.white.opacity(0.035))
                        )
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: sideMarginW)

                // Center Unibody Force-Touch Glass Trackpad (100% pure, zero text clutter!)
                ZStack(alignment: .trailing) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(red: 0.068, green: 0.073, blue: 0.086))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.8)
                        )

                    // Subtle 1.5pt hairline glow ONLY while actively scrolling on the invisible right rim
                    if isEdgeScrolling {
                        Capsule()
                            .fill(LapDuoTheme.amber.opacity(0.8))
                            .frame(width: 2, height: max(24, geo.size.height * 0.48))
                            .padding(.trailing, 4)
                            .allowsHitTesting(false)
                    }

                    MultiTouchTrackpadRepresentable(
                        sensitivity: sensitivity,
                        onMoveDelta: { dx, dy in
                            session.sendPointerDelta(dx: dx, dy: dy)
                        },
                        onLeftClick: {
                            session.sendMouseButton(.left, action: .click)
                        },
                        onRightClick: {
                            session.sendMouseButton(.right, action: .click)
                        },
                        onScrollDelta: { dx, dy in
                            session.sendScroll(dx: dx, dy: -dy)
                        },
                        onEdgeScrollActiveChanged: { active in
                            withAnimation(.easeOut(duration: 0.12)) {
                                isEdgeScrolling = active
                            }
                        }
                    )
                }
                .frame(width: padW, height: geo.size.height)

                // Right MacBook Palmrest (rejects right thumb palm touches while typing)
                Color.clear
                    .frame(width: max(0, geo.size.width - padW - sideMarginW))
            }
        }
    }
}
