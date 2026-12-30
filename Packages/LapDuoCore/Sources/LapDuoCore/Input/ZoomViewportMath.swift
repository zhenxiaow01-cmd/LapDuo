import CoreGraphics
import Foundation

// MARK: - Pinch-Anchored Zoom & Precision Optical Loupe Geometry (`LapDuo 3.0`)

public struct ZoomViewportState: Equatable, Sendable {
    public var zoom: CGFloat
    public var panOffset: CGSize

    public init(zoom: CGFloat = 1.0, panOffset: CGSize = .zero) {
        self.zoom = zoom
        self.panOffset = panOffset
    }
}

public enum ZoomViewportMath {
    /// Clamps pan offset so the zoomed desktop content always covers its viewport bounds without dead voids.
    public static func clampPan(
        _ pan: CGSize,
        fittedSize: CGSize,
        zoom: CGFloat
    ) -> CGSize {
        guard zoom > 1.02 else { return .zero }
        let maxPanX = max(0, (fittedSize.width * (zoom - 1.0)) * 0.5)
        let maxPanY = max(0, (fittedSize.height * (zoom - 1.0)) * 0.5)
        return CGSize(
            width: max(-maxPanX, min(maxPanX, pan.width)),
            height: max(-maxPanY, min(maxPanY, pan.height))
        )
    }

    /// Computes new zoom + pan so the remote desktop point directly beneath `anchorInContainer` stays
    /// pinned under the user's two fingers during pinch gestures (zero drift!).
    public static func anchoredZoom(
        currentZoom: CGFloat,
        currentPan: CGSize,
        scaleRatio: CGFloat,
        anchorInContainer: CGPoint,
        containerSize: CGSize,
        fittedSize: CGSize,
        minZoom: CGFloat = 1.0,
        maxZoom: CGFloat = 3.5
    ) -> ZoomViewportState {
        let clampedOld = max(minZoom, min(maxZoom, currentZoom))
        let nextZoom = max(minZoom, min(maxZoom, clampedOld * scaleRatio))
        guard nextZoom > 1.02 else {
            return ZoomViewportState(zoom: 1.0, panOffset: .zero)
        }
        let cx = containerSize.width * 0.5
        let cy = containerSize.height * 0.5
        let actualRatio = nextZoom / max(0.001, clampedOld)

        // Screen coord relative to container center: P = anchor - center
        // Keeping underlying content point fixed:
        // (P - pan_new) / nextZoom == (P - pan_old) / oldZoom
        // => pan_new = P - actualRatio * (P - pan_old)
        let px = anchorInContainer.x - cx
        let py = anchorInContainer.y - cy
        let rawPan = CGSize(
            width: px - actualRatio * (px - currentPan.width),
            height: py - actualRatio * (py - currentPan.height)
        )
        let clamped = clampPan(rawPan, fittedSize: fittedSize, zoom: nextZoom)
        return ZoomViewportState(zoom: nextZoom, panOffset: clamped)
    }

    /// Converts a touch point in container coordinates to normalized `[0, 1]` remote desktop coordinates.
    public static func normalizedDesktopPoint(
        for point: CGPoint,
        containerSize: CGSize,
        fittedSize: CGSize,
        zoom: CGFloat,
        panOffset: CGSize
    ) -> CGPoint? {
        let scaledW = fittedSize.width * zoom
        let scaledH = fittedSize.height * zoom
        guard scaledW > 1, scaledH > 1 else { return nil }
        let centerX = containerSize.width * 0.5 + panOffset.width
        let centerY = containerSize.height * 0.5 + panOffset.height
        let nx = (point.x - (centerX - scaledW * 0.5)) / scaledW
        let ny = (point.y - (centerY - scaledH * 0.5)) / scaledH
        guard (-0.03...1.03).contains(nx) && (-0.03...1.03).contains(ny) else { return nil }
        return CGPoint(x: min(1.0, max(0.0, nx)), y: min(1.0, max(0.0, ny)))
    }

    /// Computes a collision-free optical loupe center above the fingertip, flipping gracefully to the side/below
    /// when the finger approaches the top notch or screen edges so the magnifier is NEVER clipped.
    public static func loupeCenter(
        forFinger point: CGPoint,
        containerSize: CGSize,
        loupeDiameter: CGFloat = 116,
        topSafeMargin: CGFloat = 16
    ) -> CGPoint {
        let radius = loupeDiameter * 0.5
        let pad: CGFloat = 10
        let lift: CGFloat = radius + 34

        var x = point.x
        var y = point.y - lift

        // If finger is too close to the top edge, place the loupe to the left/right or below
        if y - radius < topSafeMargin + pad {
            let roomRight = containerSize.width - (point.x + radius + 36)
            let roomLeft = point.x - (radius + 36)
            if roomRight >= pad {
                x = point.x + radius + 30
                y = max(topSafeMargin + radius + pad, point.y - 12)
            } else if roomLeft >= pad {
                x = point.x - radius - 30
                y = max(topSafeMargin + radius + pad, point.y - 12)
            } else {
                y = point.y + lift
            }
        }

        let clampedX = min(max(radius + pad, x), max(radius + pad, containerSize.width - radius - pad))
        let clampedY = min(max(topSafeMargin + radius + pad, y), max(topSafeMargin + radius + pad, containerSize.height - radius - pad))
        return CGPoint(x: clampedX, y: clampedY)
    }
}
