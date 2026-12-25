import LapDuoCore
import SwiftUI
import UIKit

/// Native UIKit multi-touch trackpad surface embedded in the lower half of iPhone Duo:
/// - 1-finger move -> velocity-accelerated cursor motion (`TrackpadKinematics`)
/// - 1-finger tap  -> Left click + crisp Taptic micro-switch snap
/// - 2-finger tap  -> Right click + dual-detent Taptic pulse
/// - 2-finger drag -> Smooth 2D scroll + ratchet wheel Taptic ticks
struct MultiTouchTrackpadRepresentable: UIViewRepresentable {
    var sensitivity: Double
    var onMoveDelta: (Double, Double) -> Void
    var onLeftClick: () -> Void
    var onRightClick: () -> Void
    var onScrollDelta: (Double, Double) -> Void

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
    }
}

final class TrackpadTouchUIView: UIView {
    var kinematics = TrackpadKinematics(sensitivity: 1.15, scrollStepPoints: 14.0, leftEdgeSystemGuardPoints: 24.0)
    var ratchet = ScrollRatchetAccumulator(stepPoints: 14.0)

    var onMoveDelta: ((Double, Double) -> Void)?
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onScrollDelta: ((Double, Double) -> Void)?

    private var activeTouches: Set<UITouch> = []
    private var maxSimultaneousTouches: Int = 0
    private var touchBeganTimestamp: TimeInterval = 0
    private var totalMovementPoints: CGFloat = 0
    private var lastCentroid: CGPoint = .zero
    private var lastMoveTimestamp: TimeInterval = 0
    private var isBlockedByLeftEdgeGuard = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouches.isEmpty, let first = touches.first {
            let loc = first.location(in: self)
            isBlockedByLeftEdgeGuard = kinematics.isInsideLeftEdgeGuard(startX: loc.x)
            touchBeganTimestamp = first.timestamp
            lastMoveTimestamp = first.timestamp
            totalMovementPoints = 0
            maxSimultaneousTouches = 0
            ratchet.reset()
        }
        activeTouches.formUnion(touches)
        maxSimultaneousTouches = max(maxSimultaneousTouches, activeTouches.count)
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

        if activeTouches.count >= 2 {
            // Two-finger smooth scroll + discrete haptic wheel detents
            let ticks = ratchet.consume(dx: rawDX, dy: rawDY)
            if ticks.ticksX != 0 || ticks.ticksY != 0 {
                Task { @MainActor in
                    TapticEngineManager.shared.scrollWheelTick()
                }
            }
            onScrollDelta?(Double(rawDX) * 2.2, Double(rawDY) * 2.4)
        } else {
            let vec = kinematics.acceleratedDelta(rawDX: rawDX, rawDY: rawDY, dtSeconds: dt)
            onMoveDelta?(Double(vec.dx), Double(vec.dy))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let endTime = touches.first?.timestamp ?? CACurrentMediaTime()
        activeTouches.subtract(touches)

        if activeTouches.isEmpty {
            let elapsed = endTime - touchBeganTimestamp
            if !isBlockedByLeftEdgeGuard && elapsed < 0.25 && totalMovementPoints < 11.0 {
                if maxSimultaneousTouches >= 2 {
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

/// Complete CNC Glass Taptic Trackpad assembly with:
/// 1. Multi-touch precision surface
/// 2. Right-edge knurled ratchet scroll wheel strip
/// 3. Physical micro-switch Left / Drag-Lock / Right click bar
struct TapticTrackpadView: View {
    @ObservedObject var session: RemoteSessionClient
    let sensitivity: Double
    var compactMode: Bool = false

    @State private var wheelRatchet = ScrollRatchetAccumulator(stepPoints: 13.0)
    @State private var lastWheelY: CGFloat?
    @State private var isLeftPressed = false
    @State private var isRightPressed = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                // Main multi-touch trackpad glass plate
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LapDuoTheme.trackpadSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                        )

                    // Subtle CNC crosshair & gesture legend watermark
                    VStack(spacing: 4) {
                        Image(systemName: "hand.point.up.braille")
                            .font(.system(size: compactMode ? 15 : 18, weight: .light))
                            .foregroundStyle(LapDuoTheme.textMuted.opacity(0.45))
                        if !compactMode {
                            Text("单指移动/轻点左键 · 双指轻点右键 · 双指或右侧滚轮滑动")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(LapDuoTheme.textMuted.opacity(0.55))
                        }
                    }
                    .allowsHitTesting(false)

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
                        }
                    )
                }

                // Dedicated right-edge knurled mechanical scroll wheel strip
                knurledScrollWheelStrip
                    .frame(width: compactMode ? 30 : 36)
            }

            // Bottom micro-switch physical click buttons
            microSwitchBar
                .frame(height: compactMode ? 34 : 38)
        }
    }

    private var knurledScrollWheelStrip: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LapDuoTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(lastWheelY != nil ? LapDuoTheme.amber.opacity(0.65) : LapDuoTheme.borderSubtle, lineWidth: 1)
                    )

                VStack(spacing: 6) {
                    ForEach(0..<max(6, Int(geo.size.height / 14)), id: \.self) { _ in
                        Capsule()
                            .fill(lastWheelY != nil ? LapDuoTheme.amber.opacity(0.75) : Color.white.opacity(0.14))
                            .frame(width: 14, height: 2)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let currentY = value.location.y
                        if let prev = lastWheelY {
                            let dy = currentY - prev
                            let ticks = wheelRatchet.consume(dx: 0, dy: dy)
                            if ticks.ticksY != 0 {
                                TapticEngineManager.shared.scrollWheelTick()
                            }
                            session.sendScroll(dx: 0, dy: -Double(dy) * 2.6)
                        }
                        lastWheelY = currentY
                    }
                    .onEnded { _ in
                        lastWheelY = nil
                        wheelRatchet.reset()
                    }
            )
        }
    }

    private var microSwitchBar: some View {
        HStack(spacing: 6) {
            // Left Micro-Switch
            microSwitchButton(
                title: "左键",
                subtitle: "双击可连点",
                isPressed: $isLeftPressed,
                isHighlighted: false,
                onPressDown: {
                    TapticEngineManager.shared.trackpadPressDown()
                },
                onRelease: {
                    TapticEngineManager.shared.trackpadReleaseUp()
                    session.sendMouseButton(.left, action: .click)
                },
                onDoubleTap: {
                    TapticEngineManager.shared.rightClickDetent()
                    session.sendMouseButton(.left, action: .doubleClick)
                }
            )

            // Drag Lock Center Toggle (for window dragging / code text selection)
            Button {
                session.toggleDragLock()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: session.isDragLocked ? "lock.fill" : "hand.draw")
                        .font(.system(size: 11, weight: .semibold))
                    if !compactMode {
                        Text(session.isDragLocked ? "拖拽中" : "拖拽锁")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .foregroundStyle(session.isDragLocked ? Color.black : LapDuoTheme.textSecondary)
                .frame(width: compactMode ? 44 : 82)
                .frame(maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(session.isDragLocked ? LapDuoTheme.amber : LapDuoTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(LapDuoTheme.borderSubtle, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            // Right Micro-Switch
            microSwitchButton(
                title: "右键",
                subtitle: "",
                isPressed: $isRightPressed,
                isHighlighted: false,
                onPressDown: {
                    TapticEngineManager.shared.rightClickDetent()
                },
                onRelease: {
                    TapticEngineManager.shared.trackpadReleaseUp()
                    session.sendMouseButton(.right, action: .click)
                },
                onDoubleTap: nil
            )
        }
    }

    private func microSwitchButton(
        title: String,
        subtitle: String,
        isPressed: Binding<Bool>,
        isHighlighted: Bool,
        onPressDown: @escaping () -> Void,
        onRelease: @escaping () -> Void,
        onDoubleTap: (() -> Void)?
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isPressed.wrappedValue ? LapDuoTheme.keycapPressed : LapDuoTheme.keycap)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isHighlighted ? LapDuoTheme.amber : LapDuoTheme.borderSubtle, lineWidth: 1)
                )

            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LapDuoTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(isPressed.wrappedValue ? 0.98 : 1.0)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onDoubleTap?()
            }
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !isPressed.wrappedValue {
                        isPressed.wrappedValue = true
                        onPressDown()
                    }
                }
                .onEnded { _ in
                    if isPressed.wrappedValue {
                        isPressed.wrappedValue = false
                        onRelease()
                    }
                }
        )
    }
}
