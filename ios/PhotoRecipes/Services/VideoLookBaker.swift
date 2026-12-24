import AVFoundation
import CoreImage
import Foundation
import UIKit

/// Bakes the active Creative Look into a recorded movie, matching still JPEG bake.
/// Preview LUT stays preview-only. On failure the original file is kept.
enum VideoLookBaker {
    /// Returns `source` when there is no look to bake, or when export fails.
    static func bake(source: URL, look: CreativeLook?) async -> URL {
        guard VideoCapturePolicy.shouldBakeLook(look), let look else { return source }
        let asset = AVURLAsset(url: source)
        let composition = AVMutableVideoComposition(asset: asset) { request in
            let input = request.sourceImage.clampedToExtent()
            let graded = CreativeLookEngine.shared.graded(input, look: look)
                .cropped(to: request.sourceImage.extent)
            request.finish(with: graded, context: nil)
        }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("protune-look-\(UUID().uuidString).mov")
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            return source
        }
        export.outputURL = out
        export.outputFileType = .mov
        export.videoComposition = composition
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        if export.status == .completed, FileManager.default.fileExists(atPath: out.path) {
            return out
        }
        try? FileManager.default.removeItem(at: out)
        return source
    }

    /// First-frame thumbnail for the finder last-capture chip.
    static func thumbnail(url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let time = CMTime(seconds: 0.05, preferredTimescale: 600)
        return await withCheckedContinuation { cont in
            generator.generateCGImageAsynchronously(for: time) { image, _, _ in
                if let image {
                    cont.resume(returning: UIImage(cgImage: image))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }
}
