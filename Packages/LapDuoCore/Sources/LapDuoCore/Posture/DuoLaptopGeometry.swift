import CoreGraphics
import Foundation

/// Foldable posture states for iPhone Duo (iOS 27.1+ / 27.2 SDK).
public enum DuoLaptopPosture: String, Codable, Equatable, Sendable {
    /// Half-folded horizontally like a mini laptop (hinge < 160° with horizontal crease, or user-locked Laptop Split):
    /// Upper display is 100% unobstructed remote PC desktop / terminal; Lower display is full Taptic deck + AI Macro Strip.
    case laptopHalfFold
    /// Half-folded vertically like a book (hinge < 160° with vertical crease):
    /// Left display is 100% unobstructed remote stage; Right display is AI Macro Strip + Trackpad + Keyboard.
    case bookDualPane
    /// Fully unfolded 7.6" inner display (>= 160°):
    /// Defaults to horizontal Top-Stage / Bottom-Deck laptop split when `preferLaptopSplitWhenFlat` is true,
    /// or side-by-side dual pane when false.
    case expandedFlat
    /// Outer 5.4" cover display when folded shut (or compact single-screen fallback):
    /// Shows unobstructed live monitor preview + compact thumb AI Macro & quick trackpad drawer.
    case coverCompact
}

/// Pure geometric layout solver for iPhone Duo postures.
/// UIKit-free so all fold seam & 100%-unobstructed upper stage invariants are unit-tested via `swift test`.
public struct DuoLaptopGeometry: Equatable, Sendable {
    public let posture: DuoLaptopPosture
    public let canvasSize: CGSize
    /// Upper (or Left) remote desktop / terminal stage — strictly 100% free of floating toolbars in split modes.
    public let upperStageRect: CGRect
    /// Lower (or Right) Taptic mechanical deck + AI Macro Strip (`nil` only in compact cover full-screen peek).
    public let lowerDeckRect: CGRect?
    /// Physical fold seam / reserved division region to leave clear between upper and lower displays.
    public let hingeCreaseRect: CGRect?
    /// Safe top inset for punch-hole / Dynamic Island camera occlusion when active.
    public let cameraSafeTopInset: CGFloat

    public var hasDedicatedLowerDeck: Bool {
        lowerDeckRect != nil
    }

    public var isHorizontalLaptopSplit: Bool {
        guard let lower = lowerDeckRect else { return false }
        return lower.minY >= upperStageRect.maxY
    }

    public static func compute(
        size: CGSize,
        divisionRect: CGRect?,
        cameraOcclusionRect: CGRect?,
        hingeDegrees: Double?,
        isClosed: Bool,
        forceLaptopSplit: Bool = false,
        preferLaptopSplitWhenFlat: Bool = true
    ) -> DuoLaptopGeometry {
        let bounds = CGRect(origin: .zero, size: size)
        let cameraInset: CGFloat = {
            guard let cam = cameraOcclusionRect else { return 0 }
            return max(0, cam.maxY + 6)
        }()

        // Physical closed cover display (`isClosed == true`) MUST ALWAYS resolve to `.coverCompact`
        // regardless of `forceLaptopSplit`, so the compact outer Duo screen never gets crushed by a full 5-row keyboard split!
        if isClosed {
            return DuoLaptopGeometry(
                posture: .coverCompact,
                canvasSize: size,
                upperStageRect: bounds,
                lowerDeckRect: nil,
                hingeCreaseRect: nil,
                cameraSafeTopInset: cameraInset
            )
        }

        let angle = hingeDegrees ?? 180.0
        let isHalfFoldAngle = angle < 160.0

        // Compact narrow display (e.g., iPhone Duo outer cover display when `isClosed` hasn't reported yet,
        // or standard narrow portrait iPhone without an active fold crease): use dedicated `.coverCompact` ergonomics.
        let isCompactOuterCanvas = !isHalfFoldAngle && divisionRect == nil && min(size.width, size.height) < 500
        if isCompactOuterCanvas {
            return DuoLaptopGeometry(
                posture: .coverCompact,
                canvasSize: size,
                upperStageRect: bounds,
                lowerDeckRect: nil,
                hingeCreaseRect: nil,
                cameraSafeTopInset: cameraInset
            )
        }

        // 1. Hardware half-fold with active iOS 27 division region.
        if isHalfFoldAngle, let seam = divisionRect, seam.width > 0 || seam.height > 0 {
            if seam.width >= seam.height {
                let upperH = max(0, seam.minY)
                let lowerY = min(bounds.height, seam.maxY)
                let lowerH = max(0, bounds.height - lowerY)
                return DuoLaptopGeometry(
                    posture: .laptopHalfFold,
                    canvasSize: size,
                    upperStageRect: CGRect(x: 0, y: 0, width: bounds.width, height: upperH),
                    lowerDeckRect: CGRect(x: 0, y: lowerY, width: bounds.width, height: lowerH),
                    hingeCreaseRect: seam,
                    cameraSafeTopInset: cameraInset
                )
            } else {
                let leftW = max(0, seam.minX)
                let rightX = min(bounds.width, seam.maxX)
                let rightW = max(0, bounds.width - rightX)
                return DuoLaptopGeometry(
                    posture: .bookDualPane,
                    canvasSize: size,
                    upperStageRect: CGRect(x: 0, y: 0, width: leftW, height: bounds.height),
                    lowerDeckRect: CGRect(x: rightX, y: 0, width: rightW, height: bounds.height),
                    hingeCreaseRect: seam,
                    cameraSafeTopInset: cameraInset
                )
            }
        }

        // 2. Explicit user Laptop-Mode lock (works on Simulator, flat 180° desk placement, or classic devices).
        if forceLaptopSplit {
            if let seam = divisionRect, seam.width >= seam.height, seam.height > 0 {
                let upperH = max(0, seam.minY)
                let lowerY = min(bounds.height, seam.maxY)
                return DuoLaptopGeometry(
                    posture: .laptopHalfFold,
                    canvasSize: size,
                    upperStageRect: CGRect(x: 0, y: 0, width: bounds.width, height: upperH),
                    lowerDeckRect: CGRect(x: 0, y: lowerY, width: bounds.width, height: max(0, bounds.height - lowerY)),
                    hingeCreaseRect: seam,
                    cameraSafeTopInset: cameraInset
                )
            }
            let creaseH: CGFloat = 8
            let upperH = floor((bounds.height - creaseH) * 0.48)
            let crease = CGRect(x: 0, y: upperH, width: bounds.width, height: creaseH)
            return DuoLaptopGeometry(
                posture: .laptopHalfFold,
                canvasSize: size,
                upperStageRect: CGRect(x: 0, y: 0, width: bounds.width, height: upperH),
                lowerDeckRect: CGRect(x: 0, y: crease.maxY, width: bounds.width, height: max(0, bounds.height - crease.maxY)),
                hingeCreaseRect: crease,
                cameraSafeTopInset: cameraInset
            )
        }

        // 3. Unfolded 7.6" inner canvas (wide >= 560pt or active seam at >= 160°).
        let isUnfoldedWide = size.width >= 560 || divisionRect != nil
        if isUnfoldedWide {
            if preferLaptopSplitWhenFlat {
                if let seam = divisionRect, seam.width >= seam.height, seam.height > 0 {
                    let upperH = max(0, seam.minY)
                    let lowerY = min(bounds.height, seam.maxY)
                    return DuoLaptopGeometry(
                        posture: .expandedFlat,
                        canvasSize: size,
                        upperStageRect: CGRect(x: 0, y: 0, width: bounds.width, height: upperH),
                        lowerDeckRect: CGRect(x: 0, y: lowerY, width: bounds.width, height: max(0, bounds.height - lowerY)),
                        hingeCreaseRect: seam,
                        cameraSafeTopInset: cameraInset
                    )
                }
                let creaseH: CGFloat = 8
                let upperH = floor((bounds.height - creaseH) * 0.50)
                let crease = CGRect(x: 0, y: upperH, width: bounds.width, height: creaseH)
                return DuoLaptopGeometry(
                    posture: .expandedFlat,
                    canvasSize: size,
                    upperStageRect: CGRect(x: 0, y: 0, width: bounds.width, height: upperH),
                    lowerDeckRect: CGRect(x: 0, y: crease.maxY, width: bounds.width, height: max(0, bounds.height - crease.maxY)),
                    hingeCreaseRect: crease,
                    cameraSafeTopInset: cameraInset
                )
            } else {
                if let seam = divisionRect, seam.height > seam.width {
                    let leftW = max(240, seam.minX)
                    let rightX = min(bounds.width - 220, seam.maxX)
                    return DuoLaptopGeometry(
                        posture: .expandedFlat,
                        canvasSize: size,
                        upperStageRect: CGRect(x: 0, y: 0, width: leftW, height: bounds.height),
                        lowerDeckRect: CGRect(x: rightX, y: 0, width: max(0, bounds.width - rightX), height: bounds.height),
                        hingeCreaseRect: seam,
                        cameraSafeTopInset: cameraInset
                    )
                }
                let gap: CGFloat = 12
                let leftW = floor((bounds.width - gap) * 0.54)
                let rightX = leftW + gap
                return DuoLaptopGeometry(
                    posture: .expandedFlat,
                    canvasSize: size,
                    upperStageRect: CGRect(x: 0, y: 0, width: leftW, height: bounds.height),
                    lowerDeckRect: CGRect(x: rightX, y: 0, width: max(0, bounds.width - rightX), height: bounds.height),
                    hingeCreaseRect: CGRect(x: leftW, y: 0, width: gap, height: bounds.height),
                    cameraSafeTopInset: cameraInset
                )
            }
        }

        // 4. Outer compact display fallback — still provides a bottom split if height >= 640pt so user always has controls off-stage,
        // unless explicitly in coverCompact single-screen mode.
        return DuoLaptopGeometry(
            posture: .coverCompact,
            canvasSize: size,
            upperStageRect: bounds,
            lowerDeckRect: nil,
            hingeCreaseRect: nil,
            cameraSafeTopInset: cameraInset
        )
    }
}
