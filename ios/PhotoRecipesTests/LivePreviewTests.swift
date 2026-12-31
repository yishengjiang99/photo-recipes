import CoreImage
import XCTest
@testable import PhotoRecipes

/// The finder must show the look and grade the saved still will get.
@MainActor
final class LivePreviewTests: XCTestCase {

    private let grade = ColorGrade(hueDegrees: 6, saturation: 1.1, luminosity: 0.03)

    func testPreviewMatchesStill_forEveryLiveLook() async throws {
        let source = testImage(width: 480, height: 640)
        let jpeg = try XCTUnwrap(source.jpegData(compressionQuality: 1))
        let buffer = try pixelBuffer(from: source)
        for id in CreativeLookCatalog.allIds where !CreativeLookCatalog.isSelfie(id) {
            let look = CreativeLook(id: id, intensity: 0.6)
            let still = await CameraSession.bakeOffMain(jpeg, look: look, grade: grade)
            let preview = try XCTUnwrap(
                LivePreviewRenderer.image(from: buffer, settings: LivePreviewSettings(look: look, grade: grade)), id)
            let stillImage = try XCTUnwrap(UIImage(data: still))
            XCTAssertEqual(stillImage.size, source.size, "\(id) changed the photo size")
            let a = try averageRGB(stillImage)
            let b = try averageRGB(preview)
            for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 6, "\(id): still \(a) preview \(b)") }
        }
    }

    func testPreview_keepsFrameSizeUpToTheCap() throws {
        let settings = LivePreviewSettings(look: nil, grade: grade)
        let small = try XCTUnwrap(LivePreviewRenderer.image(
            from: pixelBuffer(from: testImage(width: 810, height: 1080)), settings: settings))
        XCTAssertEqual(small.size, CGSize(width: 810, height: 1080))
        let large = try XCTUnwrap(LivePreviewRenderer.image(
            from: pixelBuffer(from: testImage(width: 1512, height: 2016)), settings: settings))
        XCTAssertEqual(large.size, CGSize(width: 1080, height: 1440))
    }

    func testSettings_identityAndStillOnlyLooks() {
        XCTAssertTrue(LivePreviewSettings(look: nil, grade: .identity).isIdentity)
        XCTAssertTrue(LivePreviewSettings(look: CreativeLook(id: "warmPop", intensity: 0), grade: .identity).isIdentity)
        XCTAssertTrue(LivePreviewSettings(look: CreativeLook(id: "selfieGlow", intensity: 0.6), grade: .identity).isIdentity)
        XCTAssertFalse(LivePreviewSettings(look: CreativeLook(id: "warmPop", intensity: 0.5), grade: .identity).isIdentity)
        XCTAssertFalse(LivePreviewSettings(look: nil, grade: grade).isIdentity)
    }

    func testSession_returnsToRawFinderOnlyWhenLookAndGradeAreGone() {
        let session = CameraSession()
        session.setActiveLook(CreativeLook(id: "warmPop", intensity: 0.5))
        session.setColorGrade(grade, owner: .auto)
        session.livePreview.image = UIImage()
        session.clearColorGrade()
        XCTAssertNotNil(session.livePreview.image, "the look still needs the rendered finder")
        session.clearActiveLook()
        XCTAssertNil(session.livePreview.image)
    }

    func testFrameRate_dropsWhenHot() {
        XCTAssertLessThan(
            LivePreviewRenderer.frameInterval(thermalState: .nominal),
            LivePreviewRenderer.frameInterval(thermalState: .serious))
    }

    func testView_hidesTintUnderRenderedFrame_andShowsOriginalOnCompare() {
        let view = CameraPreviewView.PreviewView()
        func layer(_ id: String) -> UIView? { view.subviews.first { $0.accessibilityIdentifier == id } }
        view.applyCreativeLook(CreativeLook(id: "warmPop", intensity: 0.5))
        XCTAssertEqual(layer("creativeLook")?.isHidden, false, "tint until the first frame")
        view.showLivePreview(UIImage())
        XCTAssertEqual(layer("creativeLook")?.isHidden, true, "the frame already has the look")
        view.showsOriginal = true
        XCTAssertEqual(layer("camera.livePreview")?.isHidden, true)
        view.showsOriginal = false
        view.applyCreativeLook(CreativeLook(id: "selfieGlow", intensity: 0.5))
        XCTAssertEqual(layer("creativeLook")?.isHidden, false, "selfie retouch is still-only")
    }

    // MARK: - Helpers

    private func testImage(width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors: [UIColor] = [.init(red: 0.8, green: 0.5, blue: 0.4, alpha: 1), .init(red: 0.3, green: 0.5, blue: 0.7, alpha: 1),
                                     .init(red: 0.35, green: 0.55, blue: 0.3, alpha: 1), .init(white: 0.6, alpha: 1)]
            for (i, color) in colors.enumerated() {
                color.setFill()
                ctx.fill(CGRect(x: i % 2 * width / 2, y: i / 2 * height / 2, width: width / 2, height: height / 2))
            }
        }
    }

    private func pixelBuffer(from image: UIImage) throws -> CVPixelBuffer {
        let cg = try XCTUnwrap(image.cgImage)
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, cg.width, cg.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &out)
        let buffer = try XCTUnwrap(out)
        CIContext().render(CIImage(cgImage: cg), to: buffer)
        return buffer
    }

    /// 0…255 per channel.
    private func averageRGB(_ image: UIImage) throws -> [Double] {
        let input = CIImage(cgImage: try XCTUnwrap(image.cgImage))
        let filter = try XCTUnwrap(CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]))
        var px = [UInt8](repeating: 0, count: 4)
        CIContext().render(try XCTUnwrap(filter.outputImage), toBitmap: &px, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return px.prefix(3).map(Double.init)
    }
}
