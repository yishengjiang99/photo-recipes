import CoreImage
import Foundation
import UIKit

/// Renders the photo edit stack with Core Image. The photo stays on the device;
/// chat sends only a small preview thumbnail.
enum FinalCapPhotoRenderer {
    enum RenderError: Error {
        case unreadable
        case encodeFailed
    }

    static let context = CIContext(options: [.cacheIntermediates: false])

    static func sourceImage(from data: Data) throws -> CIImage {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw RenderError.unreadable
        }
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
    }

    static func render(source: CIImage, ops: [FinalCapPhotoOp]) -> CIImage {
        var image = source.transformed(by: CGAffineTransform(translationX: -source.extent.origin.x, y: -source.extent.origin.y))
        var size = CGSize(width: image.extent.width.rounded(), height: image.extent.height.rounded())
        for op in ops where !isOutputOnly(op) {
            image = apply(op, to: image, size: size)
            size = outputSize(after: op, from: size)
            image = image.cropped(to: CGRect(origin: .zero, size: size))
        }
        let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        return image.composited(over: black)
    }

    static func canvas(after ops: [FinalCapPhotoOp], start: FinalCapCanvas) -> FinalCapCanvas {
        ops.reduce(start) { $0.applying($1) }
    }

    static func previewImage(source: CIImage, ops: [FinalCapPhotoOp], maxDimension: CGFloat = 2048) throws -> UIImage {
        var image = render(source: source, ops: ops)
        let longest = max(image.extent.width, image.extent.height)
        if longest > maxDimension {
            let scale = maxDimension / longest
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cg = context.createCGImage(image, from: image.extent) else { throw RenderError.encodeFailed }
        return UIImage(cgImage: cg)
    }

    /// JPEG thumbnail for the chat turn: longest side ≤ 512, kept under 300 KB.
    static func chatThumbnail(source: CIImage, ops: [FinalCapPhotoOp]) -> String? {
        guard var image = try? previewImage(source: source, ops: ops, maxDimension: 512),
              var data = image.jpegData(compressionQuality: 0.7) else { return nil }
        var quality: CGFloat = 0.7
        while data.count > 300_000, quality > 0.3 {
            quality -= 0.15
            guard let next = image.jpegData(compressionQuality: quality) else { break }
            data = next
        }
        guard data.count <= 300_000 else { return nil }
        return data.base64EncodedString()
    }

    static func exportData(source: CIImage, ops: [FinalCapPhotoOp], format: String) throws -> Data {
        let image = render(source: source, ops: ops)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let data: Data?
        if format == "png" {
            data = context.pngRepresentation(of: image, format: .RGBA8, colorSpace: space)
        } else {
            data = context.jpegRepresentation(
                of: image,
                colorSpace: space,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
            )
        }
        guard let data else { throw RenderError.encodeFailed }
        return data
    }

    static func outputFormat(in ops: [FinalCapPhotoOp]) -> String {
        for op in ops.reversed() {
            if case .outputFormat(let format) = op { return format }
        }
        return "jpg"
    }

    private static func isOutputOnly(_ op: FinalCapPhotoOp) -> Bool {
        if case .outputFormat = op { return true }
        return false
    }

    private static func outputSize(after op: FinalCapPhotoOp, from size: CGSize) -> CGSize {
        switch op {
        case .crop(_, _, let w, let h), .resize(let w, let h), .pad(let w, let h):
            return CGSize(width: w, height: h)
        case .rotate(let degrees):
            if FinalCapCanvas.isQuarterTurn(degrees), Int((degrees / 90).rounded()) % 2 != 0 {
                return CGSize(width: size.height, height: size.width)
            }
            return size
        default:
            return size
        }
    }

    private static func apply(_ op: FinalCapPhotoOp, to image: CIImage, size: CGSize) -> CIImage {
        let w = size.width, h = size.height
        switch op {
        case .crop(let x, let y, let cw, let ch):
            let ciY = h - CGFloat(y) - CGFloat(ch)
            return image
                .cropped(to: CGRect(x: CGFloat(x), y: ciY, width: CGFloat(cw), height: CGFloat(ch)))
                .transformed(by: CGAffineTransform(translationX: -CGFloat(x), y: -ciY))

        case .rotate(let degrees):
            let radians = -degrees * .pi / 180
            let rotated = image.transformed(by: CGAffineTransform(rotationAngle: radians))
            if FinalCapCanvas.isQuarterTurn(degrees) {
                return rotated.transformed(by: CGAffineTransform(translationX: -rotated.extent.origin.x, y: -rotated.extent.origin.y))
            }
            return image
                .transformed(by: CGAffineTransform(translationX: -w / 2, y: -h / 2))
                .transformed(by: CGAffineTransform(rotationAngle: radians))
                .transformed(by: CGAffineTransform(translationX: w / 2, y: h / 2))

        case .flipHorizontal:
            return image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(CGAffineTransform(translationX: w, y: 0)))

        case .flipVertical:
            return image.transformed(by: CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: h)))

        case .resize(let nw, let nh):
            return image.transformed(by: CGAffineTransform(scaleX: CGFloat(nw) / w, y: CGFloat(nh) / h))

        case .pad(let pw, let ph):
            let scale = min(CGFloat(pw) / w, CGFloat(ph) / h)
            let dx = (CGFloat(pw) - w * scale) / 2
            let dy = (CGFloat(ph) - h * scale) / 2
            let fitted = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: dx, y: dy)))
            return fitted.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: pw, height: ph)))

        case .colorControls(let brightness, let contrast, let saturation):
            return image.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: brightness,
                kCIInputContrastKey: contrast,
                kCIInputSaturationKey: saturation,
            ])

        case .hue(let degrees):
            return image.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: degrees * .pi / 180])

        case .colorFilter(let filter, let intensity):
            return applyColorFilter(filter, intensity: intensity, to: image)

        case .text(let string, let x, let y, let fontSize, let color):
            guard let text = renderText(string, fontSize: CGFloat(fontSize), color: color) else { return image }
            let ciY = h - CGFloat(y) - text.extent.height
            return text.transformed(by: CGAffineTransform(translationX: CGFloat(x), y: ciY)).composited(over: image)

        case .outputFormat:
            return image
        }
    }

    static let identity: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    static let sepia: [Double] = [0.393, 0.769, 0.189, 0.349, 0.686, 0.168, 0.272, 0.534, 0.131]
    static let gray: [Double] = [0.299, 0.587, 0.114, 0.299, 0.587, 0.114, 0.299, 0.587, 0.114]

    static func tint(_ keep: (Bool, Bool, Bool)) -> [Double] {
        [keep.0 ? 1 : 0.4, 0, 0, 0, keep.1 ? 1 : 0.4, 0, 0, 0, keep.2 ? 1 : 0.4]
    }

    /// 3×3 matrix mixed with identity by intensity. Same presets as FinalCap `FrameRenderer`.
    static func matrix(for filter: String, intensity: Double) -> [Double]? {
        let target: [Double]
        switch filter {
        case "red": target = tint((true, false, false))
        case "green": target = tint((false, true, false))
        case "blue": target = tint((false, false, true))
        case "yellow": target = tint((true, true, false))
        case "cyan": target = tint((false, true, true))
        case "magenta": target = tint((true, false, true))
        case "sepia": target = sepia
        case "grayscale", "black_and_white": target = gray
        case "warm": target = [1.15, 0, 0, 0, 1.0, 0, 0, 0, 0.85]
        case "cool": target = [0.85, 0, 0, 0, 1.0, 0, 0, 0, 1.15]
        default: return nil
        }
        return zip(identity, target).map { $0 * (1 - intensity) + $1 * intensity }
    }

    static func applyColorFilter(_ filter: String, intensity: Double, to image: CIImage) -> CIImage {
        switch filter {
        case "invert":
            let inverted = image.applyingFilter("CIColorInvert")
            return intensity >= 1 ? inverted : blend(inverted, over: image, amount: intensity)
        case "vintage":
            let vintage = image.applyingFilter("CIPhotoEffectTransfer")
            return intensity >= 1 ? vintage : blend(vintage, over: image, amount: intensity)
        default:
            guard let m = matrix(for: filter, intensity: intensity) else { return image }
            var out = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: m[0], y: m[1], z: m[2], w: 0),
                "inputGVector": CIVector(x: m[3], y: m[4], z: m[5], w: 0),
                "inputBVector": CIVector(x: m[6], y: m[7], z: m[8], w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            ])
            if filter == "black_and_white" {
                out = out.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 + 0.6 * intensity])
            }
            return out
        }
    }

    static func blend(_ top: CIImage, over bottom: CIImage, amount: Double) -> CIImage {
        let faded = top.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: amount)])
        return faded.composited(over: bottom)
    }

    static func renderText(_ string: String, fontSize: CGFloat, color: FinalCapRGBA) -> CIImage? {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let uiColor = UIColor(red: color.r, green: color.g, blue: color.b, alpha: color.a)
        let attributed = NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: uiColor,
        ])
        let bounds = attributed.boundingRect(with: CGSize(width: 8192, height: 8192), options: [.usesLineFragmentOrigin], context: nil)
        let size = CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            attributed.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin], context: nil)
        }
        guard let cg = rendered.cgImage else { return nil }
        return CIImage(cgImage: cg)
    }
}
