import ImageIO
import UIKit
import XCTest
@testable import PhotoRecipes

final class ProTunePhotoMetadataTests: XCTestCase {

    func testPNGRoundTrip_preservesProTuneMarkerCameraAndOptimizations() throws {
        let png = try XCTUnwrap(solidImage().pngData())
        let metadata = sampleMetadata()
        let stamped = try XCTUnwrap(ProTunePhotoMetadata.embed(into: png, metadata: metadata))

        XCTAssertEqual(ProTunePhotoMetadata.detectFormat(stamped), .png)
        XCTAssertEqual(ProTunePhotoMetadata.readPNGText(stamped, keyword: "Software"), metadata.software)
        XCTAssertEqual(ProTunePhotoMetadata.readPNGText(stamped, keyword: "Description"), "Taken with ProTune")
        XCTAssertTrue(metadata.software.hasPrefix("ProTune "))

        let decoded = try XCTUnwrap(ProTunePhotoMetadata.read(from: stamped))
        assertSample(decoded, matches: metadata)
        XCTAssertEqual(decoded.app, "ProTune")
        XCTAssertEqual(decoded.capturedBy, "ProTune")
        XCTAssertEqual(decoded.camera.iso, 200)
        XCTAssertEqual(decoded.camera.shutterSeconds, 1.0 / 120.0, accuracy: 0.000_001)
        XCTAssertEqual(decoded.optimizations.recipeId, "portrait-pop")
        XCTAssertEqual(decoded.optimizations.hsl?.hueDegrees, 3)
        XCTAssertEqual(decoded.optimizations.exposureVerify?.converged, true)
        XCTAssertEqual(decoded.optimizations.scenePrompt, "window portrait")
    }

    func testJPEGRoundTrip_preservesProTuneMarkerAndFields() throws {
        let jpeg = try XCTUnwrap(solidImage().jpegData(compressionQuality: 0.9))
        let metadata = sampleMetadata()
        let stamped = try XCTUnwrap(ProTunePhotoMetadata.embed(into: jpeg, metadata: metadata))

        XCTAssertEqual(ProTunePhotoMetadata.detectFormat(stamped), .jpeg)
        let decoded = try XCTUnwrap(ProTunePhotoMetadata.read(from: stamped))
        assertSample(decoded, matches: metadata)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(stamped as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiff = try XCTUnwrap(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFSoftware] as? String, metadata.software)
        let exif = try XCTUnwrap(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
        let comment = try XCTUnwrap(exif[kCGImagePropertyExifUserComment] as? String)
        XCTAssertTrue(comment.contains("\"capturedBy\":\"ProTune\"") || comment.contains("\"capturedBy\": \"ProTune\""))

        let xmpJSON = try XCTUnwrap(xmpCaptureJSON(from: stamped), "JPEG must carry ProTune XMP")
        let xmpDecoded = try XCTUnwrap(ProTunePhotoMetadata.decodeJSON(xmpJSON))
        assertSample(xmpDecoded, matches: metadata)
    }

    func testHEICRoundTrip_whenEncoderAvailable() throws {
        guard let heic = heicData() else {
            throw XCTSkip("HEIC encoding is not available on this simulator")
        }
        let metadata = sampleMetadata()
        let stamped = try XCTUnwrap(ProTunePhotoMetadata.embed(into: heic, metadata: metadata))
        XCTAssertEqual(ProTunePhotoMetadata.detectFormat(stamped), .heic)
        let decoded = try XCTUnwrap(ProTunePhotoMetadata.read(from: stamped))
        assertSample(decoded, matches: metadata)

        let xmpJSON = try XCTUnwrap(xmpCaptureJSON(from: stamped), "HEIC must carry ProTune XMP")
        let xmpDecoded = try XCTUnwrap(ProTunePhotoMetadata.decodeJSON(xmpJSON))
        assertSample(xmpDecoded, matches: metadata)
    }

    func testEmbedGracefully_returnsOriginalWhenBytesAreNotAnImage() {
        let junk = Data([0x00, 0x01, 0x02])
        let out = ProTunePhotoMetadata.embedGracefully(into: junk, metadata: sampleMetadata())
        XCTAssertEqual(out, junk)
        XCTAssertNil(ProTunePhotoMetadata.read(from: junk))
    }

    func testPNGReembed_replacesPreviousPayload() throws {
        let png = try XCTUnwrap(solidImage().pngData())
        var first = sampleMetadata()
        first.camera.iso = 100
        let once = try XCTUnwrap(ProTunePhotoMetadata.embed(into: png, metadata: first))
        var second = sampleMetadata()
        second.camera.iso = 400
        let twice = try XCTUnwrap(ProTunePhotoMetadata.embed(into: once, metadata: second))
        let decoded = try XCTUnwrap(ProTunePhotoMetadata.read(from: twice))
        XCTAssertEqual(decoded.camera.iso, 400)
        XCTAssertEqual(ProTunePhotoMetadata.readPNGText(twice, keyword: "Software"), second.software)
    }

    func testSoftwareLabel_includesMarketingVersionAndBuild() {
        XCTAssertEqual(ProTuneCaptureMetadata.softwareLabel(version: "2.0", build: "50"), "ProTune 2.0 (50)")
    }

    func testPreservingSource_doesNotCopyOrientationOntoUprightBake() throws {
        let rotated = try XCTUnwrap(jpegData(orientation: 6))
        let rotatedSource = try XCTUnwrap(CGImageSourceCreateWithData(rotated as CFData, nil))
        let rotatedProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(rotatedSource, 0, nil) as? [CFString: Any])
        XCTAssertEqual(intProperty(rotatedProps[kCGImagePropertyOrientation]), 6)
        let rotatedTIFF = try XCTUnwrap(rotatedProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(intProperty(rotatedTIFF[kCGImagePropertyTIFFOrientation]), 6)

        let upright = try XCTUnwrap(solidImage().jpegData(compressionQuality: 0.92))
        let stamped = try XCTUnwrap(
            ProTunePhotoMetadata.embed(
                into: upright,
                metadata: sampleMetadata(),
                preservingSource: rotated
            )
        )

        let source = try XCTUnwrap(CGImageSourceCreateWithData(stamped as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let orientation = intProperty(props[kCGImagePropertyOrientation])
        XCTAssertNotEqual(orientation, 6, "Upright baked pixels must not inherit the capture orientation")
        if let orientation {
            XCTAssertEqual(orientation, 1)
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let tiffOrientation = intProperty(tiff[kCGImagePropertyTIFFOrientation]) {
            XCTAssertNotEqual(tiffOrientation, 6)
            XCTAssertEqual(tiffOrientation, 1)
        }
        XCTAssertNotNil(ProTunePhotoMetadata.read(from: stamped))
    }

    // MARK: - Fixtures

    private func sampleMetadata() -> ProTuneCaptureMetadata {
        ProTuneCaptureMetadata.make(
            camera: .init(
                iso: 200,
                shutterSeconds: 1.0 / 120.0,
                exposureBiasEV: 0.3,
                whiteBalanceTemperature: 5200,
                whiteBalanceTint: 8,
                whiteBalanceRedGain: 1.8,
                whiteBalanceGreenGain: 1.0,
                whiteBalanceBlueGain: 1.6,
                zoomFactor: 2,
                lens: "wide",
                flashMode: "off",
                exposureLocked: true,
                focusLocked: false,
                whiteBalanceLocked: true,
                frontCamera: false
            ),
            optimizations: .init(
                autoOptimizeRan: true,
                recipeId: "portrait-pop",
                recipeName: "Portrait Pop",
                scorer: "json",
                scorerConfidence: 0.71,
                topFeatures: ["faceCloseup", "windowLight"],
                top2Margin: 0.18,
                creativeLookId: "warmGlow",
                creativeLookIntensity: 0.55,
                hsl: .init(hueDegrees: 3, saturation: 1.08, luminosity: 0.02),
                exposureVerify: .init(
                    ran: true,
                    converged: true,
                    residualEV: 0.04,
                    iterations: 1,
                    status: "converged",
                    clamped: false
                ),
                scenePrompt: "window portrait"
            ),
            capturedAt: Date(timeIntervalSince1970: 1_767_000_000),
            version: "2.0",
            build: "50"
        )
    }

    private func assertSample(_ decoded: ProTuneCaptureMetadata, matches expected: ProTuneCaptureMetadata) {
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.app, expected.app)
        XCTAssertEqual(decoded.capturedBy, expected.capturedBy)
        XCTAssertEqual(decoded.appVersion, expected.appVersion)
        XCTAssertEqual(decoded.buildNumber, expected.buildNumber)
        XCTAssertEqual(decoded.software, expected.software)
        XCTAssertEqual(decoded.camera, expected.camera)
        XCTAssertEqual(decoded.optimizations, expected.optimizations)
        XCTAssertEqual(decoded.capturedAt.timeIntervalSince1970, expected.capturedAt.timeIntervalSince1970, accuracy: 1)
    }

    private func solidImage() -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        return renderer.image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private func xmpCaptureJSON(from data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return nil }
        var found: String?
        CGImageMetadataEnumerateTagsUsingBlock(metadata, "protune:Capture" as CFString, nil) { _, tag in
            found = CGImageMetadataTagCopyValue(tag) as? String
            return false
        }
        return found
    }

    private func intProperty(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        if let uint = value as? UInt32 { return Int(uint) }
        return nil
    }

    private func jpegData(orientation: UInt32) -> Data? {
        guard let cg = solidImage().cgImage else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: orientation],
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private func heicData() -> Data? {
        guard let cg = solidImage().cgImage else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.heic" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
