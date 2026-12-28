import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Vision

/// Single catalog of every Vision request Auto Optimize's perception pass
/// actually performs. `SceneFeatureExtractor`, `PaddedFaceRetry`, and
/// `VisionWarmup` all build requests here so a warmup cannot silently drift
/// onto a different revision, option, size, format, or handler shape than
/// the first real tap.
///
/// Verified call sites (current `main`):
/// - classification: `VNClassifyImageRequest` on the 768 px downsample,
///   `VNImageRequestHandler(cvPixelBuffer:orientation:.up, options: [:])`
/// - subjects: face + human + animal + objectness saliency, same handler,
///   same 768 px buffer, one batched `perform`
/// - close-up face retry: `VNDetectFaceRectanglesRequest` on a padded
///   `CIImage` (`PaddedFaceRetry`) when the first face pass finds nothing
/// - motion: `VNGenerateOpticalFlowRequest` on a 256 px pair
///
/// Request revisions are pinned to each class's `defaultRevision` (the
/// revision an unconfigured `VN…Request()` already uses). Pinning makes
/// the warmup/extractor contract explicit and unit-testable; it does not
/// change which model the live path loads.
enum SceneVisionPipeline {
    /// Long-side cap for classification and subject detection.
    /// Matches `SceneFeatureExtractor.extract`.
    static let classifyAndSubjectsLongSide = 768
    /// Long-side cap for optical flow. Matches `extract` / `extractMotion`.
    static let opticalFlowLongSide = 256
    /// Camera `videoSettings` and `FrameDownsampler` output.
    static let pixelFormat = kCVPixelFormatType_32BGRA
    /// Extractor comment: upright frames → orientation `.up`.
    static let orientation: CGImagePropertyOrientation = .up
    /// Both the extractor and the previous warmup pass `options: [:]`.
    static let handlerOptions: [VNImageOption: Any] = [:]

    /// Full-size synthetic source for warmup. Long side 1920 matches a
    /// typical `.photo` viewfinder buffer so `FrameDownsampler` emits the
    /// same 768 / 256 shapes the live extractor produces.
    static let warmupSourceWidth = 1440
    static let warmupSourceHeight = 1920

    static let requestNames: [String] = [
        "VNClassifyImageRequest",
        "VNDetectFaceRectanglesRequest",
        "VNDetectHumanRectanglesRequest",
        "VNRecognizeAnimalsRequest",
        "VNGenerateObjectnessBasedSaliencyImageRequest",
        "VNGenerateOpticalFlowRequest",
        "VNDetectFaceRectanglesRequest.paddedCIImage",
    ]

    // MARK: - Request factories (extractor + warmup)

    static func makeClassifyRequest() -> VNClassifyImageRequest {
        let request = VNClassifyImageRequest()
        pin(request, revision: VNClassifyImageRequest.defaultRevision)
        return request
    }

    static func makeFaceRectanglesRequest() -> VNDetectFaceRectanglesRequest {
        let request = VNDetectFaceRectanglesRequest()
        pin(request, revision: VNDetectFaceRectanglesRequest.defaultRevision)
        return request
    }

    static func makeHumanRectanglesRequest() -> VNDetectHumanRectanglesRequest {
        let request = VNDetectHumanRectanglesRequest()
        pin(request, revision: VNDetectHumanRectanglesRequest.defaultRevision)
        // Live path leaves the default (full body, not upper-body-only).
        request.upperBodyOnly = false
        return request
    }

    static func makeAnimalsRequest() -> VNRecognizeAnimalsRequest {
        let request = VNRecognizeAnimalsRequest()
        pin(request, revision: VNRecognizeAnimalsRequest.defaultRevision)
        return request
    }

    static func makeSaliencyRequest() -> VNGenerateObjectnessBasedSaliencyImageRequest {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        pin(request, revision: VNGenerateObjectnessBasedSaliencyImageRequest.defaultRevision)
        return request
    }

    static func makeOpticalFlowRequest(targetedCVPixelBuffer: CVPixelBuffer) -> VNGenerateOpticalFlowRequest {
        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: targetedCVPixelBuffer)
        pin(request, revision: VNGenerateOpticalFlowRequest.defaultRevision)
        // Live path leaves `computationAccuracy` at the framework default.
        return request
    }

    static func subjectRequests() -> (
        face: VNDetectFaceRectanglesRequest,
        human: VNDetectHumanRectanglesRequest,
        animal: VNRecognizeAnimalsRequest,
        saliency: VNGenerateObjectnessBasedSaliencyImageRequest
    ) {
        (
            makeFaceRectanglesRequest(),
            makeHumanRectanglesRequest(),
            makeAnimalsRequest(),
            makeSaliencyRequest()
        )
    }

    // MARK: - Handlers (same shapes as the extractor)

    static func pixelBufferHandler(_ buffer: CVPixelBuffer) -> VNImageRequestHandler {
        VNImageRequestHandler(
            cvPixelBuffer: buffer,
            orientation: orientation,
            options: handlerOptions
        )
    }

    static func ciImageHandler(_ image: CIImage) -> VNImageRequestHandler {
        VNImageRequestHandler(
            ciImage: image,
            orientation: orientation,
            options: handlerOptions
        )
    }

    /// Compact revision stamp for telemetry, e.g. `classify=2,face=3`.
    static func revisionSummary() -> String {
        [
            "classify=\(VNClassifyImageRequest.defaultRevision)",
            "face=\(VNDetectFaceRectanglesRequest.defaultRevision)",
            "human=\(VNDetectHumanRectanglesRequest.defaultRevision)",
            "animal=\(VNRecognizeAnimalsRequest.defaultRevision)",
            "saliency=\(VNGenerateObjectnessBasedSaliencyImageRequest.defaultRevision)",
            "flow=\(VNGenerateOpticalFlowRequest.defaultRevision)",
        ].joined(separator: ",")
    }

    private static func pin(_ request: VNRequest, revision: Int) {
        request.revision = revision
        request.preferBackgroundProcessing = false
        request.usesCPUOnly = false
    }
}

/// IOSurface-backed 32BGRA buffers matching the camera `videoOutput`
/// (`kCVPixelFormatType_32BGRA`). Warmup used to allocate a malloc-backed
/// 256×256 buffer; live frames are IOSurface-backed and classified at 768.
enum SceneVisionBuffer {
    static func makeBGRA(width: Int, height: Int, fill: UInt8 = 0x7F) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            SceneVisionPipeline.pixelFormat,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        memset(base, Int32(fill), CVPixelBufferGetBytesPerRow(buffer) * height)
        return buffer
    }

    static func isIOSurfaceBacked(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetIOSurface(buffer) != nil
    }
}
