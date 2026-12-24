import UIKit
import XCTest
@testable import PhotoRecipes

@MainActor
final class EditorNavigationTests: XCTestCase {
    func testEditTabOpensWithoutAPhoto() {
        let router = CameraRouter()
        router.openEditTab()
        XCTAssertEqual(router.selectedTab, .edit)
        XCTAssertNil(router.pendingEditorJPEG)
    }

    func testOpeningAPhotoSelectsEditAndStagesTheJPEG() {
        let router = CameraRouter()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0x01])
        router.openPhotoEditor(jpeg: jpeg)
        XCTAssertEqual(router.selectedTab, .edit)
        XCTAssertEqual(router.consumePendingEditorJPEG(), jpeg)
        XCTAssertNil(router.consumePendingEditorJPEG())
    }

    func testLatestStillSurvivesRelaunchUntilAVideo() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("protune-last-capture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LastCaptureStore(directory: directory)
        let jpeg = try XCTUnwrap(Self.solidJPEG())

        XCTAssertNil(store.editableLatestStill())
        store.saveStill(jpeg)
        XCTAssertEqual(store.editableLatestStill(), jpeg)
        XCTAssertFalse(store.latestIsVideo)

        store.markLatestVideo()
        XCTAssertTrue(store.latestIsVideo)
        XCTAssertNil(store.editableLatestStill())
        XCTAssertEqual(store.loadStill(), jpeg)

        store.saveStill(jpeg)
        XCTAssertFalse(store.latestIsVideo)
        XCTAssertEqual(store.editableLatestStill(), jpeg)
    }

    func testLaunchPolicyKeepsEditPhotoOnly() {
        let jpeg = Data([0xFF, 0xD8, 0xFF])
        XCTAssertEqual(EditorLaunchPolicy.latestCapture(latestIsVideo: false, still: jpeg), .photo)
        XCTAssertEqual(EditorLaunchPolicy.latestCapture(latestIsVideo: true, still: jpeg), .video)
        XCTAssertEqual(EditorLaunchPolicy.latestCapture(latestIsVideo: false, still: nil), .none)
        XCTAssertTrue(EditorLaunchPolicy.canEditLatest(latestIsVideo: false, still: jpeg))
        XCTAssertFalse(EditorLaunchPolicy.canEditLatest(latestIsVideo: true, still: jpeg))
        XCTAssertFalse(EditorLaunchPolicy.canEditLatest(latestIsVideo: false, still: nil))
    }

    func testPhotoImportKeepsJPEGAndConvertsOtherImages() throws {
        let jpeg = try XCTUnwrap(Self.solidJPEG())
        XCTAssertEqual(EditorPhotoImport.jpegData(from: jpeg), jpeg)

        let png = try XCTUnwrap(Self.solidPNG())
        let converted = try XCTUnwrap(EditorPhotoImport.jpegData(from: png))
        XCTAssertTrue(converted.starts(with: [0xFF, 0xD8, 0xFF]))
        XCTAssertNil(EditorPhotoImport.jpegData(from: Data()))
        XCTAssertNil(EditorPhotoImport.jpegData(from: Data([0x00, 0x01])))
    }

    private static func solidJPEG() -> Data? {
        solidImage().jpegData(compressionQuality: 0.9)
    }

    private static func solidPNG() -> Data? {
        solidImage().pngData()
    }

    private static func solidImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8), format: format).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
    }
}
