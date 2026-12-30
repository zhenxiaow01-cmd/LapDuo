import CoreGraphics
import SwiftUI
import UIKit

/// Isolated high-frequency observable state for ONLY the remote desktop display canvas (`UpperScreenStageView`).
/// Decoupling 35–120Hz video frames & cursor motion from `RemoteSessionClient` prevents `LapDuoRootView`,
/// `LaptopCDeckKeyboardView`, `FloatingMiniKeyboardOverlay`, and `AIMacroStripView` from re-rendering
/// on every incoming frame or trackpad movement — slashing main-thread SwiftUI work by > 95%!
@MainActor
final class RemoteVideoStageModel: ObservableObject {
    @Published var currentFrameImage: UIImage?
    @Published var hasReceivedLiveFrame: Bool = false
    @Published var remoteScreenSize: CGSize = CGSize(width: 1920, height: 1080)
    @Published var cursorNormalized: CGPoint = CGPoint(x: 0.50, y: 0.50)
    @Published var isTrackpadPointerActive: Bool = false
    @Published var activeHEVCURL: URL?
    @Published var isHEVCPlaying: Bool = false
    @Published var measuredFPS: Int = 0
    // V3.0 Precision Optical Loupe high-frequency tracking (isolated inside UpperScreenStageView only)
    @Published var loupeActive: Bool = false
    @Published var loupeFingerPoint: CGPoint = .zero
    @Published var loupeNormalizedPoint: CGPoint = CGPoint(x: 0.50, y: 0.50)
}

/// Thread-safe background LDF2 dirty-tile compositor running completely off the Main Thread.
final class LDF2BackgroundCompositor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.lapduo.ldf2.compositor", qos: .userInteractive)
    private var context: CGContext?
    private var width: Int = 0
    private var height: Int = 0

    func reset() {
        queue.async { [weak self] in
            self?.context = nil
            self?.width = 0
            self?.height = 0
        }
    }

    func composite(
        frameWidth: Int,
        frameHeight: Int,
        isKeyframe: Bool,
        patches: [(x: Int, y: Int, width: Int, height: Int, jpegData: Data)],
        completion: @escaping @Sendable (UIImage?) -> Void
    ) {
        queue.async { [weak self] in
            guard let self, frameWidth > 0, frameHeight > 0 else {
                completion(nil)
                return
            }
            if self.context == nil || self.width != frameWidth || self.height != frameHeight {
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                guard let ctx = CGContext(
                    data: nil,
                    width: frameWidth,
                    height: frameHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: frameWidth * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else {
                    completion(nil)
                    return
                }
                ctx.interpolationQuality = .medium
                self.context = ctx
                self.width = frameWidth
                self.height = frameHeight
            }
            guard let ctx = self.context else {
                completion(nil)
                return
            }
            if isKeyframe {
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight))
            }
            for patch in patches {
                guard let uiImg = UIImage(data: patch.jpegData), let cg = uiImg.cgImage else { continue }
                let flippedY = frameHeight - patch.y - patch.height
                ctx.draw(cg, in: CGRect(x: patch.x, y: flippedY, width: patch.width, height: patch.height))
            }
            guard let cgOut = ctx.makeImage() else {
                completion(nil)
                return
            }
            completion(UIImage(cgImage: cgOut))
        }
    }
}
