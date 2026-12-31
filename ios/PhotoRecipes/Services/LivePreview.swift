import CoreImage
import UIKit

/// The processed part of the current settings that the raw preview layer cannot show:
/// the Creative Look and the HSL grade. Exposure, white balance and focus are already
/// live because they change the sensor feed itself.
struct LivePreviewSettings: Equatable, Sendable {
    /// Nil when there is no look to render live. Selfie looks run a face retouch that is
    /// still-only, so they keep the tint hint instead.
    let look: CreativeLook?
    let grade: ColorGrade

    init(look: CreativeLook?, grade: ColorGrade) {
        self.look = look.flatMap { Self.rendersLive($0) ? $0 : nil }
        self.grade = grade.clamped()
    }

    var isIdentity: Bool { look == nil && grade.isIdentity }

    static func rendersLive(_ look: CreativeLook) -> Bool {
        look.resolvedIntensity > 0
            && CreativeLookCatalog.isKnown(look.id)
            && !CreativeLookCatalog.isSelfie(look.id)
    }
}

/// Renders finder frames through the same filters, in the same order, as the still bake
/// (`CameraSession.bakeOffMain`): look first, then grade.
enum LivePreviewRenderer {
    /// Sharp on a phone-sized finder without paying for full sensor resolution.
    static let maxLongSide: CGFloat = 1440

    private static let context = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false,
    ])

    /// Seconds between rendered frames. Slower when the phone is hot.
    static func frameInterval(thermalState: ProcessInfo.ThermalState) -> CFTimeInterval {
        switch thermalState {
        case .serious, .critical: return 1.0 / 12.0
        default: return 1.0 / 24.0
        }
    }

    static func image(
        from pixelBuffer: CVPixelBuffer,
        settings: LivePreviewSettings,
        maxLongSide: CGFloat = maxLongSide
    ) -> UIImage? {
        guard !settings.isIdentity else { return nil }
        var frame = CIImage(cvPixelBuffer: pixelBuffer)
        let longSide = max(frame.extent.width, frame.extent.height)
        if longSide > maxLongSide {
            let scale = maxLongSide / longSide
            frame = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let bounds = frame.extent.integral
        if let look = settings.look {
            frame = CreativeLookEngine.shared.graded(frame, look: look)
        }
        frame = ColorGradeEngine.shared.apply(settings.grade, to: frame)
        guard let cg = context.createCGImage(frame, from: bounds) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }
}

/// Hands rendered frames straight to the preview view. Deliberately not `@Published`:
/// a frame must not re-render the whole camera screen.
@MainActor
final class LivePreviewFeed {
    var onChange: ((UIImage?) -> Void)?
    var image: UIImage? {
        didSet {
            if image == nil, oldValue == nil { return }
            onChange?(image)
        }
    }
}
