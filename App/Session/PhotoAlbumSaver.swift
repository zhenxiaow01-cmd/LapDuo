import Photos
import UIKit

/// Saves crisp full-resolution PC desktop screenshots directly into the iPhone Photos album
/// with zero iOS status-bar chrome or black letterboxing.
enum PhotoAlbumSaver {
    enum SaveResult {
        case saved
        case denied
        case failed(String)
    }

    static func saveToPhotos(_ image: UIImage) async -> SaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return .denied
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            return .saved
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
