import LapDuoCore
import SwiftUI
import UIKit

/// Native UIKit Multi-Touch Direct Touchscreen Overlay for Remote Desktop:
/// - Zero SwiftUI `Button`s or overlay HUDs — keeps the remote desktop 100% unobstructed.
/// - Single Tap: Instant 0ms-latency pixel-accurate Left Click (rapid 2nd tap pins to 1st tap coord for rock-solid Windows Double-Click).
/// - Long Press (0.42s): Right-Click context menu + dual-detent Taptic feedback + emerald ring ripple.
/// - 1-Finger Drag: Native Mouse Left-Down -> Smooth Move -> Left-Up (drag windows, scrollbars, sliders, select text).
/// - 2-Finger Drag: Natural remote wheel scroll at 1.0x, or smooth zoomed viewport panning when zoomed > 1.05x.
/// - 2-Finger Pinch: Fluid 1.0x–4.0x magnification with live clamping.
struct DirectTouchScreenOverlay: UIViewRepresentable {
    var isDirectTouchEnabled: Bool
    var isLoupePrecisionMode: Bool
    var fittedRect: CGRect
    var effectiveZoom: CGFloat
    var panOffset: CGSize
    var containerSize: CGSize

    var onTapClick: (Double, Double) -> Void
    var onRightClick: (Double, Double) -> Void
    var onDragStart: (Double, Double) -> Void
    var onDragMove: (Double, Double) -> Void
    var onDragEnd: (Double, Double) -> Void
    var onScrollDelta: (Double, Double) -> Void
    var onPinchAnchoredChanged: (CGFloat, CGPoint) -> Void
    var onPanOffsetDelta: (CGSize) -> Void
    var onThreeFingerTap: () -> Void
    var onLoupeUpdate: (Bool, CGPoint, CGPoint) -> Void

    func makeUIView(context: Context) -> DirectTouchScreenUIView {
        let view = DirectTouchScreenUIView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        applyProps(to: view)
        return view
    }

    func updateUIView(_ uiView: DirectTouchScreenUIView, context: Context) {
        applyProps(to: uiView)
    }

    private func applyProps(to view: DirectTouchScreenUIView) {
        view.isDirectTouchEnabled = isDirectTouchEnabled
        view.isLoupePrecisionMode = isLoupePrecisionMode
        view.fittedRect = fittedRect
        view.effectiveZoom = effectiveZoom
        view.panOffset = panOffset
        view.containerSize = containerSize
        view.onTapClick = onTapClick
        view.onRightClick = onRightClick
        view.onDragStart = onDragStart
        view.onDragMove = onDragMove
        view.onDragEnd = onDragEnd
        view.onScrollDelta = onScrollDelta
        view.onPinchAnchoredChanged = onPinchAnchoredChanged
        view.onPanOffsetDelta = onPanOffsetDelta
        view.onThreeFingerTap = onThreeFingerTap
        view.onLoupeUpdate = onLoupeUpdate
    }
}

final class DirectTouchScreenUIView: UIView {
    var isDirectTouchEnabled: Bool = true
    var isLoupePrecisionMode: Bool = false
    var fittedRect: CGRect = .zero
    var effectiveZoom: CGFloat = 1.0
    var panOffset: CGSize = .zero
    var containerSize: CGSize = .zero

    var onTapClick: ((Double, Double) -> Void)?
    var onRightClick: ((Double, Double) -> Void)?
    var onDragStart: ((Double, Double) -> Void)?
    var onDragMove: ((Double, Double) -> Void)?
    var onDragEnd: ((Double, Double) -> Void)?
    var onScrollDelta: ((Double, Double) -> Void)?
    var onPinchAnchoredChanged: ((CGFloat, CGPoint) -> Void)?
    var onPanOffsetDelta: ((CGSize) -> Void)?
    var onThreeFingerTap: (() -> Void)?
    var onLoupeUpdate: ((Bool, CGPoint, CGPoint) -> Void)?

    private var activeTouches: Set<UITouch> = []
    private var primaryTouch: UITouch?
    private var primaryStartPt: CGPoint = .zero
    private var primaryStartNorm: CGPoint?
    private var isDraggingLeft: Bool = false
    private var isTrackingLoupe: Bool = false
    private var didFireLongPress: Bool = false
    private var didUseMultiTouch: Bool = false
    private var maxTouchCountInGesture: Int = 0
    private var multiTouchStartTime: TimeInterval = 0
    private var multiTouchMovedDistance: CGFloat = 0
    private var longPressWork: DispatchWorkItem?
    private var lastDragEmitTime: TimeInterval = 0

    // Double-tap stabilization: pin rapid 2nd tap within 0.30s & 26pt to 1st tap's exact pixel
    private var lastTapTime: TimeInterval = 0
    private var lastTapScreenPt: CGPoint = .zero
    private var lastTapNorm: CGPoint = .zero

    // Two-finger pinch & pan/scroll state
    private var lastTwoFingerDist: CGFloat = 0
    private var lastTwoFingerCentroid: CGPoint = .zero
    private var scrollRatchet = ScrollRatchetAccumulator(stepPoints: 14.0)

    private func normalizedPoint(for pt: CGPoint) -> CGPoint? {
        let w = containerSize.width > 1 ? containerSize.width : bounds.width
        let h = containerSize.height > 1 ? containerSize.height : bounds.height
        let scaledW = fittedRect.width * effectiveZoom
        let scaledH = fittedRect.height * effectiveZoom
        guard scaledW > 1, scaledH > 1 else { return nil }
        let centerX = w * 0.5 + panOffset.width
        let centerY = h * 0.5 + panOffset.height
        let nx = (pt.x - (centerX - scaledW * 0.5)) / scaledW
        let ny = (pt.y - (centerY - scaledH * 0.5)) / scaledH
        guard (-0.03...1.03).contains(nx) && (-0.03...1.03).contains(ny) else { return nil }
        return CGPoint(x: min(1.0, max(0.0, nx)), y: min(1.0, max(0.0, ny)))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Dismiss any active iOS software keyboard immediately when user touches the remote desktop!
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let wasEmpty = activeTouches.isEmpty
        activeTouches.formUnion(touches)
        if wasEmpty {
            maxTouchCountInGesture = activeTouches.count
            multiTouchStartTime = CACurrentMediaTime()
            multiTouchMovedDistance = 0
        } else {
            maxTouchCountInGesture = max(maxTouchCountInGesture, activeTouches.count)
        }

        if wasEmpty, activeTouches.count == 1, let t = touches.first {
            primaryTouch = t
            let pt = t.location(in: self)
            primaryStartPt = pt
            primaryStartNorm = normalizedPoint(for: pt)
            isDraggingLeft = false
            isTrackingLoupe = false
            didFireLongPress = false
            didUseMultiTouch = false
            scrollRatchet.reset()

            if isLoupePrecisionMode, let startNorm = primaryStartNorm {
                isTrackingLoupe = true
                onLoupeUpdate?(true, pt, startNorm)
                onDragMove?(Double(startNorm.x), Double(startNorm.y))
                Task { @MainActor in
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                }
            } else if isDirectTouchEnabled, let startNorm = primaryStartNorm {
                scheduleLongPress(atScreenPt: pt, norm: startNorm)
            }
        } else if activeTouches.count >= 2 {
            cancelLongPress()
            if isTrackingLoupe {
                isTrackingLoupe = false
                onLoupeUpdate?(false, .zero, .zero)
            }
            if isDraggingLeft, let t = primaryTouch, let norm = normalizedPoint(for: t.location(in: self)) {
                isDraggingLeft = false
                onDragEnd?(Double(norm.x), Double(norm.y))
            }
            didUseMultiTouch = true
            let pair = twoFingerMetrics()
            lastTwoFingerDist = pair.distance
            lastTwoFingerCentroid = pair.centroid
            scrollRatchet.reset()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouches.count >= 2 {
            let pair = twoFingerMetrics()
            let dx = pair.centroid.x - lastTwoFingerCentroid.x
            let dy = pair.centroid.y - lastTwoFingerCentroid.y
            multiTouchMovedDistance += hypot(dx, dy)
            let prevDist = lastTwoFingerDist
            lastTwoFingerDist = pair.distance
            lastTwoFingerCentroid = pair.centroid

            if prevDist > 20 && pair.distance > 20 {
                let ratio = pair.distance / prevDist
                if abs(ratio - 1.0) > 0.004 {
                    onPinchAnchoredChanged?(ratio, pair.centroid)
                }
            }

            if effectiveZoom > 1.05 {
                onPanOffsetDelta?(CGSize(width: dx, height: dy))
            } else if activeTouches.count == 2 {
                let ticks = scrollRatchet.consume(dx: dx, dy: dy)
                if ticks.ticksX != 0 || ticks.ticksY != 0 {
                    Task { @MainActor in
                        TapticEngineManager.shared.scrollWheelTick()
                    }
                }
                onScrollDelta?(Double(dx) * 2.0, Double(-dy) * 2.4)
            }
            return
        }

        if isTrackingLoupe, let t = primaryTouch, touches.contains(t) {
            let pt = t.location(in: self)
            if let norm = normalizedPoint(for: pt) {
                onLoupeUpdate?(true, pt, norm)
                let now = CACurrentMediaTime()
                if now - lastDragEmitTime >= 0.014 {
                    lastDragEmitTime = now
                    onDragMove?(Double(norm.x), Double(norm.y))
                }
            }
            return
        }

        guard isDirectTouchEnabled, !didUseMultiTouch, !didFireLongPress,
              let t = primaryTouch, touches.contains(t) else {
            return
        }
        let pt = t.location(in: self)
        let moved = hypot(pt.x - primaryStartPt.x, pt.y - primaryStartPt.y)

        if moved >= 9.0 {
            cancelLongPress()
            guard let norm = normalizedPoint(for: pt) else { return }
            if !isDraggingLeft {
                isDraggingLeft = true
                let startNorm = primaryStartNorm ?? norm
                Task { @MainActor in
                    TapticEngineManager.shared.mechKeyPress(isModifier: false)
                }
                onDragStart?(Double(startNorm.x), Double(startNorm.y))
                lastDragEmitTime = CACurrentMediaTime()
            } else {
                let now = CACurrentMediaTime()
                if now - lastDragEmitTime >= 0.012 {
                    lastDragEmitTime = now
                    onDragMove?(Double(norm.x), Double(norm.y))
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let endedPrimary = primaryTouch.map { touches.contains($0) } ?? false
        let endPt = primaryTouch?.location(in: self) ?? primaryStartPt
        activeTouches.subtract(touches)

        if endedPrimary {
            cancelLongPress()
            if isTrackingLoupe {
                isTrackingLoupe = false
                onLoupeUpdate?(false, .zero, .zero)
                if !didUseMultiTouch, let norm = normalizedPoint(for: endPt) ?? primaryStartNorm {
                    spawnTouchRipple(at: endPt, isRightClick: false)
                    Task { @MainActor in
                        TapticEngineManager.shared.trackpadPressDown()
                    }
                    onTapClick?(Double(norm.x), Double(norm.y))
                }
            } else if isDraggingLeft {
                isDraggingLeft = false
                if let norm = normalizedPoint(for: endPt) ?? primaryStartNorm {
                    onDragEnd?(Double(norm.x), Double(norm.y))
                }
            } else if isDirectTouchEnabled && !didFireLongPress && !didUseMultiTouch {
                if let norm = normalizedPoint(for: endPt) ?? primaryStartNorm {
                    let now = CACurrentMediaTime()
                    let isRapidSecondTap = (now - lastTapTime) <= 0.30
                        && hypot(endPt.x - lastTapScreenPt.x, endPt.y - lastTapScreenPt.y) <= 26.0
                    let targetNorm = isRapidSecondTap ? lastTapNorm : norm
                    lastTapTime = now
                    lastTapScreenPt = endPt
                    lastTapNorm = targetNorm

                    spawnTouchRipple(at: endPt, isRightClick: false)
                    Task { @MainActor in
                        TapticEngineManager.shared.trackpadPressDown()
                    }
                    onTapClick?(Double(targetNorm.x), Double(targetNorm.y))
                }
            }
            primaryTouch = nil
            primaryStartNorm = nil
        }

        if activeTouches.isEmpty {
            let gestureDuration = CACurrentMediaTime() - multiTouchStartTime
            if maxTouchCountInGesture >= 3 && gestureDuration <= 0.34 && multiTouchMovedDistance < 28 {
                Task { @MainActor in
                    TapticEngineManager.shared.mechKeyPress(isModifier: true)
                }
                onThreeFingerTap?()
            }
            didUseMultiTouch = false
            didFireLongPress = false
            isDraggingLeft = false
            isTrackingLoupe = false
            maxTouchCountInGesture = 0
            lastTwoFingerDist = 0
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelLongPress()
        if isTrackingLoupe {
            isTrackingLoupe = false
            onLoupeUpdate?(false, .zero, .zero)
        }
        if isDraggingLeft, let norm = primaryStartNorm {
            isDraggingLeft = false
            onDragEnd?(Double(norm.x), Double(norm.y))
        }
        activeTouches.removeAll()
        primaryTouch = nil
        primaryStartNorm = nil
        didUseMultiTouch = false
        didFireLongPress = false
        maxTouchCountInGesture = 0
    }

    private func scheduleLongPress(atScreenPt pt: CGPoint, norm: CGPoint) {
        cancelLongPress()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isDraggingLeft, !self.didUseMultiTouch, self.primaryTouch != nil else { return }
            self.didFireLongPress = true
            self.spawnTouchRipple(at: pt, isRightClick: true)
            Task { @MainActor in
                TapticEngineManager.shared.rightClickDetent()
            }
            self.onRightClick?(Double(norm.x), Double(norm.y))
        }
        longPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42, execute: work)
    }

    private func cancelLongPress() {
        longPressWork?.cancel()
        longPressWork = nil
    }

    private func twoFingerMetrics() -> (distance: CGFloat, centroid: CGPoint) {
        let arr = Array(activeTouches)
        guard arr.count >= 2 else { return (0, .zero) }
        let p0 = arr[0].location(in: self)
        let p1 = arr[1].location(in: self)
        let dist = hypot(p1.x - p0.x, p1.y - p0.y)
        let mid = CGPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
        return (dist, mid)
    }

    private func spawnTouchRipple(at point: CGPoint, isRightClick: Bool) {
        let size: CGFloat = isRightClick ? 34 : 24
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: size, height: size)).cgPath
        ring.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        ring.position = point
        ring.fillColor = (isRightClick
            ? UIColor(red: 0.063, green: 0.773, blue: 0.608, alpha: 0.22)
            : UIColor.white.opacityColor(0.18)).cgColor
        ring.strokeColor = (isRightClick
            ? UIColor(red: 0.063, green: 0.773, blue: 0.608, alpha: 0.95)
            : UIColor.white.opacityColor(0.85)).cgColor
        ring.lineWidth = isRightClick ? 2.0 : 1.4
        layer.addSublayer(ring)

        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.45
        scaleAnim.toValue = isRightClick ? 1.55 : 1.35

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = 1.0
        opacityAnim.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, opacityAnim]
        group.duration = isRightClick ? 0.36 : 0.26
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak ring] in
            ring?.removeFromSuperlayer()
        }
        ring.add(group, forKey: "touchRipple")
        CATransaction.commit()
    }
}

private extension UIColor {
    func opacityColor(_ alpha: CGFloat) -> UIColor {
        withAlphaComponent(alpha)
    }
}
