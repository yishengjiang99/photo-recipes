import CoreGraphics
import SwiftUI
import XCTest
@testable import PhotoRecipes

/// iPhone Duo layout policy: regular iPhones stay stacked, the inner display
/// splits, and Photo/Video stays left of the shutter.
final class DuoLayoutPolicyTests: XCTestCase {
    func testRegularIPhoneStaysStacked() {
        let phone = CGSize(width: 393, height: 852)
        XCTAssertFalse(DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: .compact))
        XCTAssertFalse(DuoLayoutPolicy.usesOuterComfortLayout(horizontalSizeClass: .compact, size: phone))
        XCTAssertTrue(FinderChromeLayout.shutterRowFits(width: phone.width, compact: false))
        XCTAssertTrue(FinderChromeLayout.mediaModeSitsLeftOfShutter)
    }

    func testIPhoneSEStaysStacked() {
        let se = CGSize(width: 375, height: 667)
        XCTAssertFalse(DuoLayoutPolicy.usesOuterComfortLayout(horizontalSizeClass: .compact, size: se))
        XCTAssertTrue(FinderChromeLayout.shutterRowFits(width: se.width, compact: true))
    }

    func testDuoOuterUsesComfortLayoutAndFitsShutterRow() {
        // Outer display is about 466 × 678 pt.
        let outer = CGSize(width: 466, height: 678)
        XCTAssertFalse(DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: .compact))
        XCTAssertTrue(DuoLayoutPolicy.usesOuterComfortLayout(horizontalSizeClass: .compact, size: outer))
        XCTAssertTrue(FinderChromeLayout.shutterRowFits(width: outer.width, compact: true))
        XCTAssertTrue(DuoLayoutPolicy.mediaModeSitsLeftOfShutter)
    }

    func testDuoInnerSplitsPreviewAndInspector() {
        XCTAssertTrue(DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: .regular))
        let inner = CGSize(width: 669, height: 951)
        XCTAssertFalse(DuoLayoutPolicy.usesOuterComfortLayout(horizontalSizeClass: .regular, size: inner))
        let preview = DuoLayoutPolicy.previewColumnWidth(totalWidth: inner.width)
        let inspector = DuoLayoutPolicy.inspectorColumnWidth(totalWidth: inner.width)
        XCTAssertEqual(preview + inspector, inner.width, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(preview, 320)
        XCTAssertGreaterThanOrEqual(inspector, 280)
        XCTAssertTrue(FinderChromeLayout.shutterRowFits(width: preview, compact: false))
    }

    func testPhotoVideoMissOnDuoOuterDoesNotFocus() {
        let height: CGFloat = 678
        let pickerY = height - 190
        XCTAssertFalse(
            FinderChromeLayout.allowsFocusTap(
                y: pickerY,
                viewHeight: height,
                topChrome: 160,
                bottomChrome: 280,
                keyboardPad: 0
            )
        )
    }
}

@MainActor
final class DuoSessionPersistenceTests: XCTestCase {
    func testCameraWorkspaceKeepsFinderState() {
        let workspace = CameraWorkspace()
        workspace.sceneNote = "Backlit canyon"
        workspace.finderMediaMode = .video
        workspace.lastCaptureJPEG = Data([0xFF, 0xD8])
        workspace.lastCaptureIsVideo = false
        workspace.inspectorTab = .looks
        workspace.showControlsDrawer = true

        XCTAssertEqual(workspace.sceneNote, "Backlit canyon")
        XCTAssertEqual(workspace.finderMediaMode, .video)
        XCTAssertEqual(workspace.lastCaptureJPEG, Data([0xFF, 0xD8]))
        XCTAssertEqual(workspace.inspectorTab, .looks)
        XCTAssertTrue(workspace.showControlsDrawer)
        let session = workspace.session
        XCTAssertTrue(workspace.session === session)
    }

    func testEditorSessionSurvivesADisplayChange() {
        let store = EditorSessionStore()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0x01])
        store.open(jpeg: jpeg)
        store.model?.draft = "Make it warmer"
        let first = store.existingModel(for: jpeg)
        store.open(jpeg: jpeg)
        XCTAssertTrue(store.existingModel(for: jpeg) === first)
        XCTAssertEqual(store.pathJPEG, jpeg)
        store.close()
        XCTAssertNil(store.pathJPEG)
        XCTAssertNil(store.existingModel(for: jpeg))
    }

    func testLibrarySelectionSurvivesOnTheRouter() {
        let router = CameraRouter()
        router.librarySelectedRecipeId = "leading-lines"
        router.openLibrary()
        XCTAssertEqual(router.selectedTab, .library)
        XCTAssertEqual(router.librarySelectedRecipeId, "leading-lines")
    }
}
