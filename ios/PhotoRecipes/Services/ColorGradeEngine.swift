import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import UIKit

/// Applies a `ColorGrade` with the same CIFilters on preview frames and stills.
/// Identity is a no-op. Thread-safe: immutable context, a fresh filter per call.
final class ColorGradeEngine: @unchecked Sendable {
    static let shared = ColorGradeEngine()

    private let context: CIContext

    init() {
        context = CIContext(options: [.useSoftwareRenderer: false])
    }

    /// Grade a CIImage. Identity returns the input unchanged.
    func apply(_ grade: ColorGrade, to image: CIImage) -> CIImage {
        let g = grade.clamped()
        guard !g.isIdentity else { return image }
        var current = image
        if abs(g.hueDegrees) >= ColorGrade.identityEpsilon {
            let hue = CIFilter.hueAdjust()
            hue.inputImage = current
            hue.angle = Float(g.hueRadians)
            current = hue.outputImage ?? current
        }
        if abs(g.saturation - 1) >= ColorGrade.identityEpsilon
            || abs(g.luminosity) >= ColorGrade.identityEpsilon {
            let controls = CIFilter.colorControls()
            controls.inputImage = current
            controls.saturation = Float(g.saturation)
            controls.brightness = Float(g.luminosity)
            controls.contrast = 1
            current = controls.outputImage ?? current
        }
        return current
    }

    /// Bake the grade into JPEG data. Original data is returned on identity or failure.
    func bakeJPEG(_ data: Data, grade: ColorGrade) -> Data {
        guard !grade.isIdentity,
              let img = UIImage(data: data),
              let cg = img.cgImage else { return data }
        let input = CIImage(cgImage: cg)
        let graded = apply(grade, to: input)
        guard let out = context.createCGImage(graded, from: graded.extent) else { return data }
        let baked = UIImage(cgImage: out, scale: img.scale, orientation: img.imageOrientation)
        return baked.jpegData(compressionQuality: 0.92) ?? data
    }
}
