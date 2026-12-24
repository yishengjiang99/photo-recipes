import XCTest
@testable import PhotoRecipes

/// Pinch-to-zoom math for the live finder. CameraSession needs a capture
/// device, so these tests pin the policy the gesture and `setZoomFactor` share.
final class CameraZoomPolicyTests: XCTestCase {

    func testClamp_staysInsideDeviceRange() {
        XCTAssertEqual(CameraZoomPolicy.clamp(1.0, min: 1, max: 8), 1.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(2.5, min: 1, max: 8), 2.5)
        XCTAssertEqual(CameraZoomPolicy.clamp(0.4, min: 1, max: 8), 1.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(12, min: 1, max: 8), 8.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(0.5, min: 0.5, max: 10), 0.5)
    }

    func testClamp_rejectsNonFiniteAndNonPositive() {
        XCTAssertEqual(CameraZoomPolicy.clamp(.nan, min: 1, max: 8), 1.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(.infinity, min: 1, max: 8), 1.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(0, min: 1, max: 8), 1.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(-2, min: 1, max: 8), 1.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(2, min: .nan, max: 8), 2.0)
        XCTAssertEqual(CameraZoomPolicy.clamp(2, min: 1, max: .nan), 1.0)
    }

    func testPinch_scalesFromGestureStart() {
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 1, magnification: 2, min: 1, max: 8),
            2.0, accuracy: 1e-9
        )
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 2, magnification: 0.5, min: 1, max: 8),
            1.0, accuracy: 1e-9
        )
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 1.5, magnification: 1, min: 1, max: 8),
            1.5, accuracy: 1e-9
        )
    }

    func testPinch_clampsToDeviceRange() {
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 1, magnification: 20, min: 1, max: 6),
            6.0, accuracy: 1e-9
        )
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 2, magnification: 0.1, min: 1, max: 6),
            1.0, accuracy: 1e-9
        )
    }

    func testPinch_recipeZoomIsTheNextGestureStart() {
        // Auto Optimize / a recipe wrote 2×; the next pinch starts there.
        let afterRecipe = 2.0
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: afterRecipe, magnification: 1.5, min: 1, max: 8),
            3.0, accuracy: 1e-9
        )
    }

    func testPinch_badMagnificationKeepsStart() {
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 2.2, magnification: .nan, min: 1, max: 8),
            2.2, accuracy: 1e-9
        )
        XCTAssertEqual(
            CameraZoomPolicy.factor(start: 2.2, magnification: 0, min: 1, max: 8),
            2.2, accuracy: 1e-9
        )
    }

    func testLabel_matchesSetZoomFactorReadout() {
        XCTAssertEqual(CameraZoomPolicy.label(1), "1.0×")
        XCTAssertEqual(CameraZoomPolicy.label(2), "2.0×")
        XCTAssertEqual(CameraZoomPolicy.label(1.24), "1.2×")
        XCTAssertEqual(CameraZoomPolicy.label(1.26), "1.3×")
        XCTAssertEqual(CameraZoomPolicy.label(.nan), "1.0×")
    }

    func testReadout_hiddenAtOneUnlessPinching() {
        XCTAssertFalse(CameraZoomPolicy.showsReadout(zoom: 1, isPinching: false))
        XCTAssertFalse(CameraZoomPolicy.showsReadout(zoom: 1.02, isPinching: false))
        XCTAssertTrue(CameraZoomPolicy.showsReadout(zoom: 1, isPinching: true))
        XCTAssertTrue(CameraZoomPolicy.showsReadout(zoom: 2, isPinching: false))
        XCTAssertTrue(CameraZoomPolicy.showsReadout(zoom: 0.5, isPinching: false))
    }

    func testDirtyOverride_onlyWhenZoomMoved() {
        XCTAssertFalse(CameraZoomPolicy.didChangeZoom(from: 1, to: 1))
        XCTAssertFalse(CameraZoomPolicy.didChangeZoom(from: 2, to: 2.005))
        XCTAssertTrue(CameraZoomPolicy.didChangeZoom(from: 1, to: 1.4))
        XCTAssertTrue(CameraZoomPolicy.didChangeZoom(from: 2, to: 1))
    }

    func testFocusTap_suppressedBrieflyAfterPinch() {
        let ended = Date()
        let until = ended.addingTimeInterval(CameraZoomPolicy.focusTapSuppression)
        XCTAssertTrue(CameraZoomPolicy.shouldSuppressFocusTap(now: ended, until: until))
        XCTAssertTrue(
            CameraZoomPolicy.shouldSuppressFocusTap(
                now: ended.addingTimeInterval(0.1),
                until: until
            )
        )
        XCTAssertFalse(
            CameraZoomPolicy.shouldSuppressFocusTap(
                now: until.addingTimeInterval(0.01),
                until: until
            )
        )
        XCTAssertFalse(CameraZoomPolicy.shouldSuppressFocusTap(now: ended, until: nil))
    }

    @MainActor
    func testSession_pinchWithoutDevice_isNoOp() {
        let session = CameraSession()
        XCTAssertEqual(session.zoomFactor, 1)
        session.applyPinchZoom(start: 1, magnification: 2)
        XCTAssertEqual(session.zoomFactor, 1, "no capture device → pinch cannot write zoom")
        session.setZoomFactor(3)
        XCTAssertEqual(session.zoomFactor, 1)
    }
}
