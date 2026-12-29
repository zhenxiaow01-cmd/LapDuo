import Foundation
import UIKit

/// Lightweight on-disk & in-memory cache of the most recent remote Windows desktop frame per host.
/// Lets the photorealistic laptop display show your actual desktop softly sleeping behind glass,
/// making the zoom transition from launch -> live desktop visually seamless.
final class LastFrameSnapshotCache {
    static let shared = LastFrameSnapshotCache()

    private let memCache = NSCache<NSString, UIImage>()
    private let ioQueue = DispatchQueue(label: "com.lapduo.snapshotCache", qos: .utility)
    private let folderURL: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        folderURL = caches.appendingPathComponent("LapDuoSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
    }

    func load(forKey rawKey: String) -> UIImage? {
        let key = sanitize(rawKey)
        if let cached = memCache.object(forKey: key as NSString) {
            return cached
        }
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else {
            return nil
        }
        memCache.setObject(img, forKey: key as NSString)
        return img
    }

    func save(_ image: UIImage, forKey rawKey: String) {
        let key = sanitize(rawKey)
        let scaled = Self.downscale(image, maxWidth: 960)
        memCache.setObject(scaled, forKey: key as NSString)
        let url = fileURL(for: key)
        ioQueue.async {
            if let jpeg = scaled.jpegData(compressionQuality: 0.78) {
                try? jpeg.write(to: url, options: .atomic)
            }
        }
    }

    private func fileURL(for sanitizedKey: String) -> URL {
        folderURL.appendingPathComponent("last_\(sanitizedKey).jpg")
    }

    private func sanitize(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
        return filtered.isEmpty ? "default" : filtered
    }

    private static func downscale(_ image: UIImage, maxWidth: CGFloat) -> UIImage {
        let sz = image.size
        guard sz.width > maxWidth, sz.width > 0, sz.height > 0 else { return image }
        let ratio = maxWidth / sz.width
        let target = CGSize(width: floor(sz.width * ratio), height: floor(sz.height * ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
